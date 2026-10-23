import Foundation
#if canImport(llama)
import llama
#endif

/// 端侧本地推理客户端：用 llama.cpp（GGUF 模型）在设备上跑，实现 LLMClient 协议。
///
/// 为什么是它而非 MLX：GGUF 生态最大（HuggingFace 海量模型/量化档），量化最精细，
/// iOS 集成成熟。选 llama.cpp 更适合"多模型 + 精细量化"的端侧场景。
///
/// 依赖：Package.swift 里的 LlamaFramework（llama.cpp 官方 xcframework）。
/// 没链接时用 #if 保护，走占位（抛错），保证核心库仍可编译。
///
/// 用法：`let c = try LlamaClient(modelPath: "<沙箱里的 .gguf 路径>")`，然后当普通 LLMClient 用。
/// 加载/推理是 CPU/GPU 重活，放到后台线程（actor 串行化，避免并发调用同一 ctx）。
#if canImport(llama)
public actor LlamaClient: LLMClient {
    private let model: OpaquePointer
    private let ctx: OpaquePointer
    private let vocab: OpaquePointer
    private let nCtx: Int32
    private let nBatch: Int32

    /// 加载 GGUF 模型。modelPath 为设备上 .gguf 的绝对路径。
    /// - contextLength: 上下文窗口（token）。手机内存有限，默认 4096。
    public init(modelPath: String, contextLength: Int32 = 4096) throws {
        llama_backend_init()

        var mparams = llama_model_default_params()
        // iOS: 尽量把层放 GPU(Metal)。-1 = 全部 offload 到 GPU。
        mparams.n_gpu_layers = 999
        guard let m = llama_model_load_from_file(modelPath, mparams) else {
            throw LlamaError.loadFailed(modelPath)
        }
        self.model = m
        self.vocab = llama_model_get_vocab(m)

        var cparams = llama_context_default_params()
        cparams.n_ctx = UInt32(contextLength)
        // n_batch 决定一次 llama_decode 能喂的最大 token 数。设为 = n_ctx，
        // 这样长 prompt 分块喂时每块都不会超上限（超了 ggml 会直接 abort）。
        cparams.n_batch = UInt32(contextLength)
        guard let c = llama_init_from_model(m, cparams) else {
            llama_model_free(m)
            throw LlamaError.contextFailed
        }
        self.ctx = c
        self.nCtx = contextLength
        self.nBatch = contextLength
    }

    deinit {
        llama_free(ctx)
        llama_model_free(model)
    }

    // MARK: LLMClient

    nonisolated public func stream(
        systemPrompt: String,
        messages: [Message],
        tools: [any Tool],
        onTextDelta: @Sendable (String) -> Void
    ) async throws -> Message {
        // 注：端侧小模型 function-calling 弱，这里只做纯文本生成（不喂 tools）。
        let prompt = Self.buildPrompt(system: systemPrompt, messages: messages)
        let text = try await generate(prompt: prompt, onToken: onTextDelta)
        return Message(role: .assistant, content: [.text(text)], stopReason: .endTurn)
    }

    // MARK: 推理循环

    private func generate(prompt: String, maxTokens: Int = 512, onToken: @Sendable (String) -> Void) throws -> String {
        // 1. tokenize
        var tokens = tokenize(prompt, addBOS: true)
        guard !tokens.isEmpty else { return "" }
        if Int32(tokens.count) >= nCtx { throw LlamaError.contextOverflow }

        // 2. sampler chain：top-k → top-p → temp → dist（典型配置）
        let sparams = llama_sampler_chain_default_params()
        guard let smpl = llama_sampler_chain_init(sparams) else { throw LlamaError.contextFailed }
        defer { llama_sampler_free(smpl) }
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(smpl, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(0.7))
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(0xFFFFFFFF))  // 随机种子

        // 3. 分块喂 prompt：每块不超过 n_batch，避免单次 decode 超上限触发 ggml_abort。
        var output = ""
        var nCur = Int32(tokens.count)
        let chunk = max(1, Int(nBatch))
        var i = 0
        while i < tokens.count {
            let end = min(i + chunk, tokens.count)
            var slice = Array(tokens[i..<end])
            try slice.withUnsafeMutableBufferPointer { buf in
                let batch = llama_batch_get_one(buf.baseAddress, Int32(buf.count))
                if llama_decode(ctx, batch) != 0 { throw LlamaError.decodeFailed }
            }
            i = end
        }

        // 4. 逐 token 生成
        for _ in 0..<maxTokens {
            if Task.isCancelled { break }
            let newToken = llama_sampler_sample(smpl, ctx, -1)
            if llama_vocab_is_eog(vocab, newToken) { break }   // 结束
            let piece = tokenToPiece(newToken)
            output += piece
            onToken(piece)

            nCur += 1
            if nCur >= nCtx { break }
            // 把新 token 喂回去继续
            var one = newToken
            let stop: Bool = try withUnsafeMutablePointer(to: &one) { p in
                let batch = llama_batch_get_one(p, 1)
                if llama_decode(ctx, batch) != 0 { throw LlamaError.decodeFailed }
                return false
            }
            if stop { break }
        }
        // 清 KV cache，便于下次干净开始（简单起见每次全清）
        llama_memory_clear(llama_get_memory(ctx), true)
        return output
    }

    // MARK: 分词/detokenize

    private func tokenize(_ text: String, addBOS: Bool) -> [llama_token] {
        let utf8 = Array(text.utf8)
        let maxTokens = Int32(utf8.count) + 8
        var result = [llama_token](repeating: 0, count: Int(maxTokens))
        let n = text.withCString { cstr in
            llama_tokenize(vocab, cstr, Int32(strlen(cstr)), &result, maxTokens, addBOS, true)
        }
        if n < 0 { return [] }
        return Array(result.prefix(Int(n)))
    }

    private func tokenToPiece(_ token: llama_token) -> String {
        var buf = [CChar](repeating: 0, count: 128)
        let n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n <= 0 { return "" }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: prompt 组装（ChatML 风格，兼容大多数指令模型）

    nonisolated static func buildPrompt(system: String, messages: [Message]) -> String {
        var s = "<|im_start|>system\n\(system)<|im_end|>\n"
        for m in messages {
            switch m.role {
            case .user:
                let extra = m.images.isEmpty ? "" : "\n[附图 ×\(m.images.count)]"
                s += "<|im_start|>user\n\(m.text)\(extra)<|im_end|>\n"
            case .assistant:
                let t = m.assistantText.isEmpty ? m.text : m.assistantText
                if !t.isEmpty { s += "<|im_start|>assistant\n\(t)<|im_end|>\n" }
            case .system: s += "<|im_start|>system\n\(m.text)<|im_end|>\n"
            case .toolResult: s += "<|im_start|>user\n[工具结果] \(m.text)<|im_end|>\n"
            }
        }
        s += "<|im_start|>assistant\n"
        return s
    }

    public enum LlamaError: Error, LocalizedError {
        case loadFailed(String), contextFailed, decodeFailed, contextOverflow
        public var errorDescription: String? {
            switch self {
            case .loadFailed(let p): return "加载 GGUF 模型失败：\(p)"
            case .contextFailed: return "创建推理上下文失败"
            case .decodeFailed: return "推理 decode 失败"
            case .contextOverflow: return "输入超出上下文窗口"
            }
        }
    }
}

#else

/// 未链接 llama 框架时的占位。
public struct LlamaClient: LLMClient {
    public init(modelPath: String, contextLength: Int32 = 4096) throws {
        throw NSError(domain: "LlamaClient", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "未链接 llama.cpp 框架（LlamaFramework）。请确认 Package.swift 的 binaryTarget 已生效。"
        ])
    }
    public func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                       onTextDelta: @Sendable (String) -> Void) async throws -> Message {
        throw NSError(domain: "LlamaClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "llama 未链接"])
    }
}

#endif

---
name: web-browsing
description: 当需要用内嵌浏览器操作网页（读正文、点击、填表、滚动、抓数据、在已登录站点操作）时加载。教你用 browser_eval / browser_wait 两个原语现写 JS 完成任务。
---

# 内嵌浏览器操作手册

你有两个浏览器原语工具，作用于**同一个带用户登录态的可见 WebView**（用户可能已在里面登录了微博/知乎/GitHub 等）：

- `browser_eval(js)` —— 执行 JavaScript 函数体，**可用 await**，用 `return` 返回结果（对象自动 JSON 化）
- `browser_wait(selector?)` —— 轮询等待：传 CSS selector 等元素出现；不传等页面 readyState=complete

## 黄金法则（这是“准”的关键）

**每次导航或点击后，先 `browser_wait` 再读取。** 页面渲染需要时间，直接读会读到空内容——这是最常见的失败原因。

## 常用套路（照着改选择器即可，不要套死模板，按实际 DOM 写）

### 1. 打开网址
```js
// browser_eval:
location.href = "https://example.com"; return "navigating";
```
然后 `browser_wait()`（等就绪），再操作。

### 2. 读正文（去噪，优先 article/main）
```js
// browser_eval:
function extract(node){
  if(!node) return "";
  const c = node.cloneNode(true);
  c.querySelectorAll("script,style,noscript,nav,footer,header,aside,svg,iframe").forEach(e=>e.remove());
  return (c.textContent||"").replace(/\n{3,}/g,"\n\n").trim();
}
const el = document.querySelector("article") || document.querySelector("main") || document.body;
return extract(el).slice(0, 6000);
```

### 3. 点击元素（点完记得 wait）
```js
// browser_eval:
const el = document.querySelector("a.next-page");
if(!el) return "NOT_FOUND";
el.scrollIntoView({block:"center"}); el.click(); return "clicked";
```
点完调 `browser_wait("你预期出现的新元素")`。

### 4. 填表单（要派发 input/change 事件，否则响应式框架不认）
```js
// browser_eval:
const el = document.querySelector("input[name=q]");
if(!el) return "NOT_FOUND";
el.focus(); el.value = "搜索词";
el.dispatchEvent(new Event("input",{bubbles:true}));
el.dispatchEvent(new Event("change",{bubbles:true}));
return "typed";
```

### 5. 滚动触发懒加载
```js
// browser_eval:
window.scrollTo(0, document.body.scrollHeight); return "scrolled";
```
滚动后 `browser_wait` 或再 eval 检查新内容。

### 6. 抓结构化列表（返回 JSON，别返回 DOM 节点）
```js
// browser_eval:
return JSON.stringify([...document.querySelectorAll(".item")].slice(0,10).map(n=>({
  title: (n.querySelector(".title")?.innerText||"").trim(),
  href:  n.querySelector("a")?.href || ""
})));
```

### 7. 等异步内容出现再读（用 await）
```js
// browser_eval（body 可 await）:
for(let i=0;i<20;i++){
  if(document.querySelector(".loaded-content")) break;
  await new Promise(r=>setTimeout(r,300));
}
return document.querySelector(".loaded-content")?.innerText || "timeout";
```

## 定位选择器的技巧
- 先 `browser_eval` 跑 `return document.title + " | " + location.href;` 确认在对的页面
- 不确定结构时，先 `return document.body.innerText.slice(0,500);` 看页面长啥样
- 再 `return [...document.querySelectorAll("a")].slice(0,20).map(a=>a.className+"|"+a.innerText.slice(0,30));` 探选择器

## 限制（诚实告知用户，别硬试）
- **登录态**：需要登录的站点，先让用户在「打开浏览器 / 登录网站」界面里登一次，你再操作同一页面
- **反爬**：大厂站点可能返回验证码/空页，读到异常内容就如实告诉用户
- **跨域 iframe**：同源策略下读不到跨域 iframe 里的内容

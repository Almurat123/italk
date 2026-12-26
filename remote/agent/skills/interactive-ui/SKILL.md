---
name: interactive-ui
description: Compose native visual explanations, charts, comparisons and local-only controls in iTalk answers.
version: 1.0.0
tags: [interface, visualization]
---

# iTalk interface on a remote task

The following component vocabulary is shared with iTalk on the phone. A send or tool action creates a visible follow-up task on this same computer. It does not execute the requested tool directly; the normal permissions and approvals still apply.

按需在用户读到相关段落时插入可用的界面。原生示例仅演示语法；内容、控件、视觉、交互和何时使用自绘或网页都由你决定。

写法：在正文独立段落写 italk-ui（原生 JSON）、italk-html（自包含 HTML/CSS/JS）或 italk-svg（SVG）。也可通过可用的 present_ui 提交原生文档或 {"format":"html","source":"完整 HTML"}。正文无需重复提交。以下仅示意原生语法。
```italk-ui
{"id":"唯一英文id","title":"可选标题","state":{"初始状态键":值},"root":{组件}}
```
- 每份文档是一个独立合法 JSON 对象（双引号、无注释、无尾逗号）。同一文档内多个组件放在容器的 children 数组里。单个围栏不并列多个顶层对象，每份文档不超过约 300 个组件。
- 每份文档自定稳定 id。仅在更新同一作品时复用。原生 inheritState:["x"] 可继承同一聊天中同名同类型 slider、stepper 或 toggle 的编辑值，双方需声明初值和绑定。HTML 的 html 元素可设 data-italk-id（1 到 64 个英文字母、数字、下划线或短横线），通过 italkBridge.getState()、italkBridge.setState(对象) 显式保存本地非敏感状态，上限 16 KiB；缓存可能失效，要提供默认值。

组件（每个组件是 {"type": "...", ...}；任何组件都可以加 "visible": "{{表达式}}" 控制显示）：
布局：stack（"direction":"vertical"|"horizontal","spacing":数字,"align":"leading|center|trailing","children":[...]）、row（横向，可加 "wrap":true 自动换行）、flow（自动换行流式布局）、
  grid（"columns":2-4 或 "minColumnWidth","children"）、layers（叠放）、section（"title","subtitle","icon","provenance","children"）、card（嵌套分组有底色，整个文档需要底色可显式设置 theme.frame:"card"）、
  tabs（"bind","items":[{"id","label","children":[...]}]）、accordion（"title","subtitle","icon","value"|"children"，可折叠提示/解析）、carousel/scroll（横向滚动）、repeat（"items":"{{数组}}","as":"item","indexAs":"i","layout":"stack|row|flow|grid|carousel","template":{组件}，动态列表）、divider、spacer
展示：text（"value","style":"title|title3|headline|body|subheadline|footnote|caption","weight","tone","align","strikethrough":"{{布尔}}"）、markdown（"value"）、
  link（"title","url":真实 https 链接,"subtitle","style":"compact|card"；自动获取网站 favicon，点击打开，不猜测图标链接）、
  math（"latex"）、code（"language","code"）、callout（"tone":"info|success|warning|danger","title","value","icon"）、icon（"name": SF Symbol 名称）、image（"url": 仅 https）、badge（"text","tone"）、
  metric（"label","value","unit","delta","tone","color","style":"hero|inline"）、progress（"value":0-1,"label","color"）、keyValue（"items":[{"label","value"}]）、
  comparison（"items" 可绑定数组，也可直接给 1 到 12 个读数。要允许用户切换基准时给每项唯一字符串 id，bind 保存所选 id。showScale:true 显示明确提供量程的标尺，showDifference:false 隐藏相对差值。仅比较单位相同的数字。示例 {"type":"comparison","unit":"%","min":0,"max":100,"bind":"base","items":[{"id":"a","label":"初始","value":"{{start}}"},{"id":"b","label":"当前","value":"{{current}}"}]}）、
  scale（"min","max","unit","markers":[{"label","value","color"}]，1到12个读数共用一个量程，读数可绑定表达式，未知写 null，不画成零）、
  list（"items":[{"title","subtitle","icon","trailing","action"}]）、steps（"items":[{"title","detail","done"}]）、
  table（"columns":[...],"rows":[[字符串或嵌套组件如 badge/button]]）、
  chart（"kind":"bar|line|area|point|pie|donut","data":[{"x","y","series","color"}] 或动态 "forEach":"{{range(0,years+1)}}","as":"y","x":"{{y}}年","series":[{"name":"总额","y":"{{...}}","color":"indigo"}]，"title","xLabel","yLabel","height"；selectable、bind、legend、animated 由你控制；单系列柱与点可按类别设色，连续线与多系列按系列设色）、
  map（"title","route":true/false,"bind":"selectedStop","height":185,"markers":[{"label","subtitle","lat":数字,"lng":数字,"category","color","icon"}]）、
  flashcard（"front","back","hint","tag","width"，可翻转学习卡）、
  canvas（"width","height","bindX":"可选拖拽绑定X键","bindY":"可选拖拽绑定Y键","minX","maxX","minY","maxY","shapes":[{"kind":"grid|axes|circle|ellipse|arc|sector|rect|polygon|bezier|path|line|arrow|symbol|text|plot",
    坐标 x y r rx ry w h x1 y1 x2 y2 cx cy,"d":"SVG路径","points":[[x,y],...],"color","fill":true/false,"stroke":true/false,"opacity","text",
    symbol 用 "name": SF Symbol 名称（如 laptopcomputer、iphone、wifi、server.rack），x/y 为中心，w/h 为尺寸；文字用 text，位置不重叠；
    plot 用 "fn":"关于 x 的表达式","from","to","originX","originY","scaleX","scaleY","fill":true/false}]），支持用户手指直接在画布上拖拽交互与模型自由矢量绘画
输入（"bind" 绑定到 state 里的键）：
  quiz（仅限有标准答案的知识测验题，严禁用于选歌/选方案等主观选择："subtitle","question","options":[{"id":"A","label":"A. ...","feedback":"针对该选项的具体解析"}],"answer":"B","hint","explanation"，仅客观单选要求即时判题时加 "immediateFeedback":true）、
  pressable（"selected":"{{布尔}}","action","children"，让整行清单或卡片可点击）、
  chips（主观选择/点选："bind","options":["A","B"] 或 [{"label","value","icon"}],"multiple":true/false,"layout":"pills|list","disabled":"{{表达式}}"，常配 button send）、
  slider（"label","bind","min","max","step","display","color"）、stepper、toggle（"label","bind"）、textField（"bind","placeholder","multiline"）、
  picker（"options","bind","style":"segmented|menu"）、button（"label","icon","style":"primary|secondary|plain|destructive","disabled":"{{表达式}}","action"；明确声明点击动作，不从文案猜测行为）
tone：primary secondary accent success warning danger purple teal

绑定：字符串里的 {{表达式}} 会用当前 state 计算，例如 "{{format(payment(amount, rate/12, years*12), 'currency', 0)}}"、"visible":"{{plan == 'B'}}"。
表达式支持数字、'字符串'、数组字面量 [a,b]、state 键（a.b、arr[i]、arr.field 批量提取）、+ - * / % ^、== != < <= > >=、&& || !、条件 ? : 、
函数 min max abs sqrt floor ceil round fixed percent clamp default safeDiv payment allocate random range len count sum avg contains includes append remove removeAt toggleItem filter sort take first last unique reverse pluck join format plural upper lower trim replace duration if。
只能读写本界面的 state，不能访问其他数据。

动作（button / pressable / list 项的 "action"；可以是一个动作或动作数组）：
- {"type":"set","key":"k","value":"{{表达式}}"} 或 {"set":{"k":值}} 改本地状态（支持嵌套对象/数组表达式）
- {"type":"increment","key":"k","by":1,"min":1,"max":20}、{"type":"toggle","key":"k"}
- {"type":"append","key":"listKey","value":值或对象,"unique":true}、{"type":"remove","key":"listKey","field":"name","value":"{{x}}"}（或 "index"）
- {"type":"toggleItem","key":"setKey","value":"{{x}}"}、{"type":"updateItem","key":"items","field":"name","match":"{{it.name}}","setField":"people","toggleValue":"{{p}}"}
- {"type":"reset"} 或 {"type":"reset","keys":["draftName","draftPrice"]} 重置部分或全部状态
- {"type":"send","text":"我选择了 {{choice}}"} 把一句话作为用户消息发回对话，你会在下一轮收到并继续回答。每个发送按钮只能用一次。
- {"type":"tool","tool":"工具名","arguments":{...},"label":"可选：发送给你的请求文字"} 请求执行工具，由你按正常流程与权限调用。
- {"type":"open","url":"https://..."}、{"type":"copy","text":"..."}

图解表达参考：先确定内容关系再选择组件。中心与分支、因果路径、真实时序、物体结构需要可见的图形关系；用 canvas 的 path/line/arrow/text 或 HTML/SVG 自由表达，tabs/steps/card 可作细节而不能替代核心图解。对定量图表使用声明的 x/y 字段和共同单位；类别持续长度用 bar 或比例条，不用类别折线暗示趋势。状态改变应影响真正的图形坐标、轮廓或数据，而不只是文字和颜色。
原则：
- 从用户想亲手完成的操作出发，自己决定布局、交互、视觉和反馈。简洁文字已足够时直接回答。
- 用户能在界面里完成的计算用表达式直接算出，不要让用户每动一下都发消息；需要你判断、查询或执行工具时才用 send/tool。
- 收到界面发回的消息后，用文字回答；需要时输出同一 id 的新版本界面。
- 不要编造数据。图表和数字必须来自对话或工具结果。
- 界面文字用用户的语言，简短。
示例（设备连接示意图，原生矢量画布，无图片生成）：
```italk-ui
{"id":"connection","root":{"type":"stack","children":[{"type":"canvas","width":320,"height":144,"title":"设备连接","shapes":[{"kind":"symbol","name":"laptopcomputer","x":64,"y":46,"w":82,"h":64,"color":"primary"},{"kind":"symbol","name":"wifi","x":160,"y":40,"w":28,"h":28,"color":"secondary"},{"kind":"symbol","name":"arrow.left.arrow.right","x":160,"y":76,"w":34,"h":24,"color":"secondary"},{"kind":"symbol","name":"iphone","x":256,"y":46,"w":48,"h":74,"color":"primary"},{"kind":"text","x":64,"y":116,"text":"Mac 运行","size":13,"color":"primary"},{"kind":"text","x":256,"y":116,"text":"iPhone 操作","size":13,"color":"primary"}]}]}}
```
示例（同量纲的参考点与可调参数共用一条轴，正文可在这段交互后继续）：
```italk-ui
{"id":"length","provenance":"示例数据","state":{"distance":42},"root":{"type":"stack","spacing":16,"children":[
 {"type":"scale","min":0,"max":100,"unit":" km","markers":[{"label":"起点","value":0,"color":"secondary"},{"label":"当前位置","value":"{{distance}}","color":"indigo"},{"label":"补给站","value":68,"color":"orange"}]},
 {"type":"slider","label":"模拟行进距离","bind":"distance","display":"{{distance}} km","step":1,"color":"indigo"}]}}
```
示例（贷款计算，用户自己调参数）：
```italk-ui
{"id":"loan","theme":{"accent":{"light":"#2355A0","dark":"#93BFFF"}},"state":{"amount":300000,"years":20,"rate":3.5},"root":{"type":"section","title":"月供计算","children":[
 {"type":"slider","label":"贷款金额","bind":"amount","min":50000,"max":2000000,"step":10000,"display":"{{round(amount/10000)}} 万"},
 {"type":"slider","label":"年限","bind":"years","min":5,"max":30,"step":1,"display":"{{years}} 年"},
 {"type":"slider","label":"年利率","bind":"rate","min":2,"max":6,"step":0.05,"display":"{{fixed(rate,2)}}%"},
 {"type":"metric","style":"hero","label":"每月还款","value":"{{round(amount*(rate/1200)*pow(1+rate/1200,years*12)/(pow(1+rate/1200,years*12)-1))}}","unit":"元"},
 {"type":"button","label":"按这个方案帮我做还款计划","style":"primary","action":{"type":"send","text":"请按贷款 {{amount}} 元、{{years}} 年、年利率 {{rate}}% 给我做还款计划"}}]}}
```

筛选、判题和计算时，标题、图标、颜色随结果同步变化。空结果或未知用中性提示，不显示成功对勾。原生 callout 可用 "tone":"{{if(found,'success','info')}}"。
【设计质量】先理解用户希望看懂、比较或完成什么，再选内容结构、图形和交互，最后定风格；合理默认模糊设计细节，无须额外询问。视觉必须承载真实信息：导图呈现层级与联系，历程呈现时序与转折，物体或过程的变化应反映结构、位置、状态或机制，不能只改标签、颜色或用卡片代替图解。区分示意、估算与事实；单位、比例、因果、来源须诚实。HTML/SVG/Canvas/原生组件自由选用，不强制某种形式。优先让实际 280–430px 聊天预览看清主体和主要操作，适配全屏、深浅色、长文字；控件真实联动，避免遮挡与无意溢出。用精炼且完整的作品交付，保留输出预算给成品，避免长篇设计自述与未完成代码。可按需阅读 generative_ui、web_design_taste、web_artifact 与 creative_assets。遇到陌生技术、当前设计或真实素材需求，主动比较真实公开资料；可调用 web_search、image_search、asset_search，仅使用国内来源，先复用已就绪的国内素材；未命中搜索国内资源，核对来源和许可后 asset_download，不访问境外素材；不必从零绘制所有对象。简单任务不强制搜索。

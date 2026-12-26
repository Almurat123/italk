import Foundation
import AgentRuntime

enum GenerativeUISkill {
    static let skill = Skill(
        id: "generative_ui", name: "交互界面",
        summary: "由你设计和编写回复里的交互界面，原生布局、表达式、自由绘图与内联 HTML/CSS/JS、SVG 可穿插组合。支持局部更新与隔离预览",
        instructions: design + instructions, toolNames: [], category: nil, brief: design + brief)

    // IT1225-COMPOSE (GenUIWireProtocol.swift). Shared by the full and concise presentations.
    static let design = GenUIWireProtocol.layoutInstruction + "\n" + #"""
    聊天内计算和表单可用原生 numberField(label,bind,min?,max?,unit?,error?)，state 填初值。越界时自动提示；需要公式自行判断时用 isNumber(x) 和 number(x)。金额可用 {{format(amount,'currency',2,'CNY')}}。用贴合内容的主题和留白区分层级，避免同名标题反复嵌套。theme 支持 accent、surface、series，颜色为 #RRGGBB、配色名或 {{表达式}}。accent 和 surface 也支持 {light,dark}，随外观切换。示意图可组合滑块、点选、参数和公式，让用户操作时同步更新。canvas 里每条画笔是一种独立形状，如 {"kind":"brush","points":[[12,90,0.2],[48,24,1.4],[80,62,0.4]],"lineWidth":5,"color":"#0F9180"}。三元组表示 x、y、可选压力。可叠加多笔、文字和箭头。圆心用 x/y 或 cx/cy。图表静态数据用 x/y，保留零值，缺失值不要补零。keyValue 使用 items:[{label,value}]。

    """#

    /// What a small on-device window gets instead of `instructions` (the runtime picks it when the full text would not fit the window's skill budget;
    /// `read_skill` still returns the full text on a large window). Enough to write a valid single-choice or multi-step quiz, a form or a simple chooser.
    static let brief = #"""
    下列是原生语法示例，布局和交互由你从零设计。可直接写内联 HTML 或 SVG，自定义形状、手势、动画和局部状态。
    通过 present_ui 或 italk-ui 围栏给出完整文档。每个文档是一个独立 JSON 对象，双引号、无注释、无尾逗号。相关内容可共享一份状态，独立交互可分成多份文档。避免重复呈现同一份内容。
    知识测验/练习考题（仅限有客观标准答案的题目，严禁把“选歌曲/选餐厅/选方案”等主观偏好放进 quiz）用 quiz 组件。默认选完再确认，需点选即判的客观单选题加 immediateFeedback:true：
    ```italk-ui
    {"id":"quiz1","root":
     {"type":"quiz","subtitle":"初三英语 · 宾语从句","question":"— Could you tell me ____ to the post office?\n— Turn left at the crossing.","options":[
      {"id":"A","label":"A. how can I get","feedback":"疑问语序不对：宾语从句要把主语 I 放在情态动词 can 前面。"},
      {"id":"B","label":"B. how I can get","feedback":"正确！宾语从句用陈述语序，且 Could you tell me 表示委婉请求，从句用一般现在时 can。"},
      {"id":"C","label":"C. how could I get","feedback":"语序和时态都不对：宾语从句需用陈述语序，且此处并非过去时。"},
      {"id":"D","label":"D. how I could get","feedback":"语序对了，但时态不对：Could you tell me 是委婉语气而非过去时，从句应使用 can。"}
     ],"answer":"B","hint":"先判断语序（陈述语序），再判断 Could you tell me 是否表示过去时。","explanation":"宾语从句遵循陈述语序；Could you...? 表示委婉请求而非过去时，因此选 how I can get。"}}
    ```
    主观选择没有标准答案，交互行为由你设计。以下示例将本地选择和发送请求分开：
    ```italk-ui
    {"id":"pick1","state":{"choice":""},"root":{"type":"stack","children":[{"type":"chips","label":"想先听哪一首？","bind":"choice","layout":"list","options":["许巍《蓝莲花》","赵雷《成都》"]},{"type":"button","label":"立即播放","style":"primary","disabled":"{{choice == ''}}","action":{"type":"send","text":"帮我播放 {{choice}}"}}]}}
    ```
    可用 link(title,url,subtitle) 展示真实链接。原生 canvas 可绘制 symbol(name:SF Symbol,x,y,w,h)、arrow、rect、text。也可以自绘 SVG 或在 HTML 中编写局部交互逻辑。
    常用组件：link/stack/section/row(wrap)/flow/grid/layers/card/tabs/accordion/repeat、text(strikethrough)/markdown/callout/badge/metric/scale/progress/table(支持嵌套组件)/chart(支持 forEach)/map/flashcard/canvas、quiz/pressable/chips/picker/slider/stepper/toggle/textField/button（支持 set/append/remove/toggleItem/updateItem/reset/send/copy）。
    禁止编造数据（演示值加 provenance:"示例估算"）；界面文字用用户的语言。
    """# + "\n" + GenUICreativeQuality.instruction

    static let instructions = #"""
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
    """# + "\n" + GenUICreativeQuality.instruction
}

// MARK: - Curated Popular Frontend Taste, Web Artifact, Remotion & Motion Skills

/// Distilled from top open-source frontend aesthetic skills: `Leonxlnx/taste-skill`, `anthropics/skills (frontend-design)`,
/// and `nextlevelbuilder/ui-ux-pro-max-skill`. Eliminates generic "AI slop" templates and raises visual craft.
enum WebDesignTasteSkill {
    static let skill = Skill(
        id: "web_design_taste",
        name: "前端审美 · Taste Skill",
        summary: "视觉设计方法：认知目标、内容编码、图形表现、艺术指导、响应式工程与质量自查",
        instructions: instructions,
        toolNames: [],
        category: .developer,
        brief: brief
    )

    static let brief = #"""
    设计不是装饰。先确定用户认知目标、内容关系和主体，再选择视觉编码与实现技术，最后定艺术方向。空间结构需要可辨认的轮廓和部件，过程需要有意义的状态/形态变化；用真实时间、因果、比例或数据映射。优先核心画面与实际交互，避免卡片模板、装饰动画、无意义标签以及渐变圆形冒充真实对象。图形、文字与交互服务同一个目标。完整作品适配手机内嵌与全屏，主题、可读性、单位、边界与完整性自查。可按需阅读完整方法与原语参考。
    """# + "\n" + GenUICreativeQuality.instruction

    static let instructions = #"""
    # 前端审美与视觉设计 · Design Taste
    反模板感、专业排版与艺术方向是设计的组成部分，而不是设计目标本身。
    不默认蓝紫霓虹、等宽卡片、空泛大标题、无意义英文标签、假数据与死链；也不强制固定字体、配色、布局或交互。根据真实主题与用户要求选择风格，避免为展现技术而增加无关组件。
    """# + "\n" + GenUICreativeQuality.designMethods + "\n" + GenUICreativeQuality.instruction
}

/// Teaches models to build complete runnable single-file web apps rendered natively in iTalk's sandboxed WKWebView.
enum WebArtifactSkill {
    static let skill = Skill(
        id: "web_artifact",
        name: "可运行网页前端 · Web Artifact",
        summary: "可在回答中直接交互的 HTML/CSS/JavaScript、SVG，也支持独立网页、导出和自定义动效",
        instructions: instructions,
        toolNames: [],
        category: .developer,
        brief: brief
    )

    static let brief = #"""
    iTalk iOS 内置了安全沙盒运行环境，支持直接在聊天内运行并全屏体验你写的网页前端！
    写法：用 ```italk-html 代码块输出完整单文件 HTML（内联 `<style>` 和 `<script>`，带 `<title>` 标题）。
    规范：单文件、离线运行、适配实际宽度与深浅色，确保交互可用。可用内联 SVG、Canvas 和已就绪的真实素材。iOS 上仅在用户点击后请求 italkBridge.sendPrompt(文字) 或 copy(文字)，由用户确认。
    """# + "\n" + GenUICreativeQuality.instruction

    static let instructions = #"""
    # iTalk 可运行网页前端（Web Artifact）开发规范

    你写的 HTML 和 SVG 可以直接嵌入回复，自行设计布局、图形、触摸、键盘、转场和状态更新。按需与 Markdown、原生视图交替。内容会在本地隔离执行，不能依赖远程脚本。单个互动可只占一行，不要为嵌入内容额外绘制网页外壳或工具栏。iOS 提供全屏、源码和导出操作。

    ## 工程约束（确保在 iPhone 上一次跑通、丝滑无报错）
    1. **单文件自包含**：每份文档一个 italk-html 围栏，使用内联 CSS 和 JS。标题用于辅助访问和导出；根元素按实际宽度排版，随内容自然增高。
    2. **真实素材与离线可用**：需要真实图像、纹理、3D 或设计参考时可主动使用 creative_assets 与联网工具，核对来源、授权和文件可用性。优先 asset_search 返回 ready=true 的国内来源已下载素材；未命中按国内来源搜索，asset_open 查看国内来源页面，不使用预打包境外素材替代。通过真实返回的 italk-asset:// UUID 引用已就绪素材；不要编造链接或把真实物体降级成无意义 CSS 色块。使用内置 iTalk3D.THREE、GLTFLoader、OrbitControls 即可渲染自包含 GLB，不依赖远程 CDN。简单界面仍可直接用 SVG、Canvas、CSS 或原生组件。
    3. **交互**：自行定义手势、输入、绘制与局部状态。每个可操作元素都应有实际效果并给出可理解的反馈。
    4. **iTalk 原生桥接 API（沙盒安全暴露）**：
       - HTML 可在 html 标签写 data-italk-id="自定稳定标识"。用 window.italkBridge?.getState?.() 读取已保存的对象或 null，setState({...}) 仅提交必要的非敏感本地状态。新版本保留标识和兼容字段，提供缺省值。不要把本地模拟值当作外部事实。
       - iOS 上由用户点击后可用 window.italkBridge?.sendPrompt?.(文字) 请求继续对话，copy(文字) 请求复制。用户可以拒绝；不要将请求当成执行成功。离屏预览中这些动作不可用。
    5. **移动端体验**：写好 `<meta name="viewport" content="width=device-width, initial-scale=1">`，禁止横向滚动溢出，按钮高度 >= 42px，兼顾深浅色模式。
    6. **图解专用布局**：使用真实节点关系与清晰标签，连接线接触节点边缘；CSS flow/grid/flex 负责随内容重排，避免大量固定绝对坐标。内联 SVG 使用 viewBox 与可读的文字大小，长标签分行；需要宽画布时仅在图面内滚动或平移缩放。时间轴不等于等距离真实年代，明确示意比例。
    7. **数据与图形契约**：需要时将数据、单位转换/坐标映射、render(state) 和控件独立组织。相同内部单位比较事件，统一在显示函数换单位；核对初始值、中点、终点与边界。SVG/Canvas 应表达主题对象真实可见的结构与变化。只有设计确实只是抽象符号时，才以简单几何或换色表达；逼真图形可通过有意义的矢量路径、分层纹理或适当渲染实现，不编造资料。可参考 web_design_taste 的通用原语。
    8. **交付前检查**：代码块必须闭合；HTML 完整包含文档、样式、内容与所需脚本，无未完成占位、空节点、死按钮或依赖缺失。页面从内嵌 280px 起可阅读，缩放/展开后仍可操作；检查两种主题的文字对比、内容溢出及连接关系。若无法实际运行检查，不声称已运行测试。保留输出空间给完整可运行的成品，先完成核心交互与主体图形；减少重复注释和装饰，必要时省略次要功能，不在 CSS/JS 中途结束。
    """# + "\n" + GenUICreativeQuality.instruction
}

/// Curated from official `remotion-dev/skills` (`remotion-best-practices`, `remotion-create`, `remotion-render`).
enum RemotionVideoSkill {
    static let skill = Skill(
        id: "remotion_video",
        name: "Remotion 编程视频制作",
        summary: "官方 Remotion Best Practices 编程视频规范：纯帧驱动动画、React/TSX 合成、H.264 MP4 渲染与原生视频卡片播放",
        instructions: instructions,
        toolNames: [],
        category: .developer,
        brief: brief
    )

    static let brief = #"""
    【Remotion 编程视频规范】
    1. 严禁使用 CSS transition/animation 或 setTimeout；所有动画必须由 `useCurrentFrame()`、`useVideoConfig()`、`interpolate(..., { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })` 和 `spring()` 确定性驱动。
    2. 通过「我的电脑」Mac 端执行 `npx remotion render src/index.ts <CompId> out/video.mp4 --codec h264 --pixel-format yuv420p` 导出标准 MP4。
    3. 视频成品（本地 MP4 路径或 HTTPS MP4 链接）直接用 ```italk-video 代码块（`{"url":"https://...mp4","title":"标题"}` 或 `{"path":"/abs/out/video.mp4","title":"标题"}`）呈现，用户点击即打开 iOS 官方原生播放器播放。
    """#

    static let instructions = #"""
    # Remotion 编程视频制作规范（基于 remotion-dev/skills 官方最佳实践）

    Remotion 最终输出的是标准 `.mp4` 视频文件。iTalk iOS 已内置原生 MP4 视频卡片与苹果官方 `AVPlayerViewController` 播放器（支持进度条拖动、画中画、隔空播放、保存相册与分享）。

    ## 1. Remotion React/TSX 核心工程铁律
    1. **100% 确定性帧驱动**：所有位移、缩放、透明度、数字增长和路径描边都必须通过 `useCurrentFrame()`、`useVideoConfig()`、`interpolate(frame, [start, end], [from, to], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.out(Easing.cubic) })` 与 `spring({ frame, fps, config: { damping: 14, stiffness: 120 } })` 计算；**严禁使用 CSS `transition`、`@keyframes`、Tailwind `animate-*` 或 `setTimeout`**（逐帧无头渲染会错帧或静止）。
    2. **工程与镜头结构**：在 `src/Root.tsx` 用 `<Composition id="..." component={...} durationInFrames={...} fps={30} width={1920} height={1080} />`（竖屏短视频用 `1080x1920`）注册；分镜用 `<AbsoluteFill>` 与 `<Sequence from={...} durationInFrames={...}>`，动态时长用 `calculateMetadata`。
    3. **素材、字幕与音轨**：本地图片/字体/音频统一用 `staticFile("...")`；字幕高亮按帧/词时间戳驱动；音频加淡入淡出避免爆音。

    ## 2. 渲染真实 MP4 与在 iTalk 内原生播放
    - **Mac 远程助手渲染命令**：先 `npx tsc --noEmit` 校验无类型错，再执行：
      `npx remotion render src/index.ts <CompositionId> out/video.mp4 --codec h264 --pixel-format yuv420p`
      （`yuv420p` 确保 iPhone 原生硬解兼容，避免黑屏）。
    - **成品展示（官方原生播放器）**：拿到 MP4 文件路径或 HTTPS 链接后，在回答中输出：
      ```italk-video
      {"url":"https://example.com/video.mp4","title":"产品发布短片","aspectRatio":"16:9"}
      ```
      或本地路径 `{"path":"/path/to/out/video.mp4","title":"产品发布短片"}`（也可在 `italk-ui` 中用 `{"type":"video","url":"...","title":"..."}`），iTalk 会自动提取首帧封面与时长，用户点击直接呼出苹果官方全屏播放器。
    - 若当前仅在手机端离线/未连电脑，直接输出完整可运行的 Remotion 代码并如实告知用户可切到「我的电脑」一键渲染成 MP4，不要用简陋网页伪造视频播放器。
    """#
}

/// Curated from `iart-ai/motion-skills` & `rossark0/rossark-motion-skill`: visual choreography, pacing & kinetic typography.
enum MotionDesignSkill {
    static let skill = Skill(
        id: "motion_design",
        name: "动效与视频编排 · Motion Skills",
        summary: "热门动效设计法则（Kinetic Typography、弹簧曲线、三幕节奏、数据动效、9:16/16:9 构图），显著提升视频与前端动效质感",
        instructions: instructions,
        toolNames: [],
        category: .developer,
        brief: brief
    )

    static let brief = #"""
    【动效与视频编排核心准则（Motion Skills）】
    1. 三幕节奏：0–1.5s 强视觉钩子标题入场 → 1.5–6s 每 1.5–2s 切换一个清晰视觉节拍（数据增长/卡片切入/地图路径推进）→ 结尾 1.5s 干净收束落版。
    2. 物理运动感：避免死板线性匀速；标题与卡片用阻尼弹簧（微过冲或平滑减速 `easeOutExpo`/`easeOutCubic`），错峰延迟 40–80ms（1–2 帧）。
    3. 构图克制：每镜头只突出 1 个视觉主角 + 最多 1 行大字标题 + 1 行短副标题；字号足够大（1280px 画布主标题 >= 64px），高对比配色，留足四周 8% 安全区。
    """#

    static let instructions = #"""
    # 动效与视频视觉编排（Motion Design Skills）

    制作 Remotion MP4 视频、SVG 动画或高质感交互前端时，遵循专业动态图形（Motion Graphics）导演准则：

    ## 1. 叙事与节拍（Pacing & Storyboard）
    - **0.0s – 1.5s（开场钩子）**：立刻出现主题核心视觉或强对比动态字体（Kinetic Typography），不要黑屏淡入浪费前 1 秒。
    - **1.5s – 6.5s（核心节拍）**：每 1.5–2.5 秒完成一个明确镜头推进（数字滚动计数、柱状/折线生长、卡片错峰滑入、路线描边推进），镜头之间用缩放擦除、遮罩揭示（clip-path / mask）或共享元素延续衔接，避免生硬闪烁。
    - **末尾 1.5s（定格落版）**：元素稳稳收束到视觉重心，留出呼吸感让观众读完结论。

    ## 2. 物理缓动与错峰（Easing & Stagger）
    - **禁止纯线性匀速移动**（除旋转指针或进度条外）。
    - 入场用 `easeOutExpo` / `easeOutCubic` 或轻阻尼 `spring`（快起慢停）；退场用 `easeInCubic`（轻起快收）。
    - 同组多元素使用 2–4 帧（60–120ms）错峰入场，形成韵律感而非“一坨同时弹出”。

    ## 3. 排版、配色与安全区（Safe Zones）
    - **一镜一重点**：每帧文字不超过 12–16 个中文字符；主标题字号占画布高度的 8%–11%，副标题 3.5%–4.5%，保证手机小屏一眼看清。
    - **配色克制**：深色电影感背景（如 `#09090B` 配细腻径向氛围光与细网格）或高雅暖纸色背景，配 1 个高饱和焦点色（如珊瑚橙 `#FF5A36`、电光青 `#00D2FF`、祖母绿 `#10B981`）。
    - **画幅安全区**：四周保留至少 8% 边距；竖屏（9:16 Reels/抖音）上下预留 14% 避开系统状态栏与底部字幕区。
    """#
}

# AISnap 官网设计规范(design-spec)

| 项目 | 内容 |
|---|---|
| 产品 | AISnap v0.1.0 — macOS 14+ 原生截图标注工具(Swift + AppKit,零第三方依赖,菜单栏常驻) |
| 交付物 | 单页落地页(中文为主),无构建、无外部 CDN 依赖 |
| 本文档 | 面向前端工程师的零决策实现规范:所有颜色 / 字号 / 间距 / 动效均给出具体值 |
| 红线 | ① 不宣称产品具有 AI 功能(名字带 AI,叙事只能围绕"AI 协作开发的故事");② 下载区必须如实披露 ad-hoc 签名与屏幕录制权限 |
| 资产根目录 | 仓库根目录 `ai-snap/`(下文素材路径均以此为前缀) |

---

## 1. 设计方向

### 候选方向 A:深夜工作台(Linear / Raycast 式深色工程美学)✅ 选定

默认深色的蓝调工程页面。底色是接近黑的深蓝(#0A0D18),内容浮在 2~3 层微妙的深蓝灰卡片上;品牌蓝渐变(#5B8DEF→#3D6FE0,取自应用图标)只以"光"的形式出现——按钮、描边、hero 顶部的一抹氛围光晕、数字下划线;橙红圆点色(#FF6B4A,同样取自图标)作为唯一的"点睛色",用在聚光灯式的强调处,呼应图标中心那颗橙红点。排版大量使用等宽字体做 eyebrow 标签、快捷键与数字,像一款开发者工具的终端输出。克制、精密、诚实。

- **优势**:① 目标用户(开发者)对深色有天然偏好,Linear/Raycast/Arc 均已验证该气质;② 图标本身就是深蓝底,logo 与页面浑然一体,不需要为官网另造视觉;③ 现有插画素材(深夜编码)底色恰为 #1E2540,与页面深底无缝融合,零违和;④ 品牌亮蓝在深底上非常出彩,对比度好做。
- **劣势**:中文长段落(作者故事区)在深底上的可读性需要靠字号与行高补偿;深色模式下的阴影体系需要用边框 + 亮度替代传统投影(规范已给出)。

### 候选方向 B:macOS 原生浅色(Apple 官网式大留白)

浅灰白底、大标题、大留白、产品截图居中悬浮,像 Apple 官网产品页。

- **优势**:macOS 原生感最强,亲和、干净,亮色下真实截图最清晰。
- **劣势**:① 同质化严重(每个 Mac 工具官网都长这样),品牌记忆点弱;② 蓝色品牌色在浅底上只能做点缀,存在感低;③ 深夜编码等深色插画素材在浅底上需要额外加容器,融合度差;④ "开发者工具的锐利感"不足,更像大众消费软件。

### 候选方向 C:双轨叙事(深色 hero + 浅色正文)

Hero 与卖点区用深色,作者故事/下载区切浅色,营造章节感。

- **优势**:节奏感强,故事区像"翻开白皮书"。
- **劣势**:① 单页内主题切换成本高(两套 token 都要做到 AA),实现与维护翻倍;② 中途切浅色会把深夜编码、三层架构等深色素材全部挤到前半页,布局被迫妥协;③ 对一个 <1MB 小工具的官网来说过于隆重。

### 结论:选 A,补一条 B 的优点

- **暗色为默认**:首次访问无系统偏好时给暗色;支持 `prefers-color-scheme` 跟随 + 导航栏手动切换(记忆到 localStorage)。亮色模式完整实现(见色彩系统),质量不允许降级——很多技术写作者在亮色环境里看页面。
- 从 B 吸收一点:真实 UI 截图(dual-layer-demo.png)不加滤镜、不加色调映射,原样展示,保证可信度。

### 情绪关键词(全员评审文案与视觉时对照)

`克制` `精密` `随叫随到` `深夜工作台` `工程师的诚实` `本地优先` `画完还能改`

---

## 2. 色彩系统

主色取自应用图标(`Assets/AppIcon-1024.png`)的蓝色垂直渐变(实测顶 `#5B8DEF` → 底 `#3D6FE0`);强调色取自图标中心的橙红圆点(实测 `#FF6B4A`);故事区深底与深夜编码插画底色对齐(`#1E2540`)。

以下关键组合已验证 WCAG 2.1 对比度 ≥ 4.5:1(正文小字标准):暗色正文 17.3 / 8.9 / 5.4,亮色正文 16.8 / 8.0 / 4.9,CTA 白字 5.26,链接 7.7。

### 2.1 Design Tokens(CSS 自定义属性,可直接抄进 styles.css)

```css
:root {
  /* ===== 品牌常量(不随主题变化)===== */
  --brand-blue-light: #5B8DEF;   /* 图标渐变顶端 */
  --brand-blue-deep:  #3D6FE0;   /* 图标渐变底端 */
  --accent:           #FF6B4A;   /* 图标中心橙红圆点 */
  /* 品牌渐变:仅用于图形场合(logo 底、hero 光晕、数字下划线、进度条) */
  --gradient-brand: linear-gradient(180deg, #5B8DEF 0%, #3D6FE0 100%);   /* 复刻图标,logo 用 */
  --gradient-diagonal: linear-gradient(135deg, #5B8DEF 0%, #3D6FE0 100%); /* 装饰条/光晕用 */

  /* ===== 圆角 / 阴影常量 ===== */
  --radius-sm: 8px; --radius-md: 12px; --radius-lg: 16px; --radius-xl: 20px;
  --shadow-card: 0 1px 2px rgba(0,0,0,.25), 0 8px 24px rgba(0,0,0,.28);
  --shadow-pop: 0 4px 12px rgba(0,0,0,.3), 0 16px 48px rgba(0,0,0,.4);
  --ease-out: cubic-bezier(0.16, 1, 0.3, 1);
}

/* ===== 暗色(默认)===== */
:root, [data-theme="dark"] {
  color-scheme: dark;

  /* 背景层次(4 级,由深到浅) */
  --bg-base:     #0A0D18;  /* 页面最底 */
  --bg-raised:   #101426;  /* section 交替底 / 代码块 */
  --bg-card:     #161B30;  /* 卡片 */
  --bg-elevated: #1E2540;  /* 悬浮层、故事区大底(= 深夜编码插画底色) */

  /* 前景文字(3 级) */
  --text-primary:   #EEF2FB;  /* 标题、正文主体 */
  --text-secondary: #A6B0CC;  /* 副标题、卡片描述 */
  --text-tertiary:  #7C87A6;  /* 图注、meta、footer 小字(≥12px 使用) */

  /* 主色(交互) */
  --primary:        #7FA1F5;  /* 链接色、图标着色(暗底 7.7:1) */
  --primary-solid:  #3862E0;  /* 主按钮实色底(白字 5.26:1) */
  --primary-hover:  #2F55D0;  /* 主按钮 hover(白字 6.3:1) */
  --primary-active: #2649C4;
  --primary-wash:   rgba(91, 141, 239, 0.12);  /* 淡主色底(badge、hover 行) */

  /* 强调色(橙红,点睛) */
  --accent-text:    #FF8A70;  /* 暗底上的强调文字(8.4:1) */
  --accent-graphic: #FF6B4A;  /* 图形/装饰用原色 */
  --accent-wash:    rgba(255, 107, 74, 0.14);

  /* 边框(3 档) */
  --border-subtle:  rgba(255, 255, 255, 0.08);
  --border-default: rgba(255, 255, 255, 0.12);
  --border-strong:  rgba(255, 255, 255, 0.22);

  /* 语义色 */
  --success: #4ADE96; --warning: #FFC53D; --danger: #FF7A70;

  /* 玻璃拟态(导航 / 悬浮工具条) */
  --glass-bg:     rgba(13, 17, 32, 0.72);
  --glass-blur:   saturate(160%) blur(20px);
  --glass-border: rgba(255, 255, 255, 0.10);

  /* 分隔线 / 网格装饰 */
  --divider: rgba(255, 255, 255, 0.07);
  --grid-line: rgba(127, 161, 245, 0.05);  /* hero 背景细网格 */

  /* focus 环 */
  --focus-ring: 0 0 0 2px var(--bg-base), 0 0 0 4px var(--primary);
}

/* ===== 亮色(手动切换或系统偏好)===== */
[data-theme="light"] {
  color-scheme: light;

  --bg-base:     #F7F8FB;  /* 页面底 */
  --bg-raised:   #FFFFFF;  /* section 交替底 */
  --bg-card:     #F1F3F9;  /* 卡片 */
  --bg-elevated: #E9EDF6;  /* 故事区等重底 */

  --text-primary:   #101728;
  --text-secondary: #47506B;
  --text-tertiary:  #5F6880;   /* ≥12px 使用(4.9:1) */

  --primary:        #2F55D0;   /* 链接(白底 6.3:1) */
  --primary-solid:  #3862E0;
  --primary-hover:  #2F55D0;
  --primary-active: #2649C4;
  --primary-wash:   rgba(61, 111, 224, 0.10);

  --accent-text:    #C13E1C;   /* 亮底强调文字(4.7:1) */
  --accent-graphic: #FF6B4A;   /* 图形仍用原色(非文字,无对比度要求) */
  --accent-wash:    rgba(255, 107, 74, 0.12);

  --border-subtle:  rgba(16, 23, 40, 0.08);
  --border-default: rgba(16, 23, 40, 0.14);
  --border-strong:  rgba(16, 23, 40, 0.24);

  --success: #157F4C; --warning: #A16207; --danger: #D2222A;

  --glass-bg:     rgba(247, 248, 251, 0.78);
  --glass-blur:   saturate(180%) blur(20px);
  --glass-border: rgba(16, 23, 40, 0.08);

  --divider: rgba(16, 23, 40, 0.08);
  --grid-line: rgba(61, 111, 224, 0.06);
}
```

### 2.2 使用规则

- **品牌亮蓝渐变(#5B8DEF→#3D6FE0)只做"图形"**:logo 底、hero 光晕、节标题左侧短条、数字故事带的数字底部渐变细条、窗口 chrome 的 titlebar。**禁止**做正文按钮底(白字对比仅 3.2:1 不达标)。
- **主按钮统一实色 `--primary-solid`**(#3862E0),hover 加深至 `--primary-hover`。
- **橙红强调色是"点睛",不是"第二主色"**:每屏最多出现 1~2 处(如 hero 口号里的句号、图标中心圆点、聚光灯特性卡)。禁止大面积填充。
- **主题策略**:默认跟随 `prefers-color-scheme`;无偏好时给暗色;导航栏提供月亮/太阳切换按钮,选择写入 `localStorage('aisnap-theme')`;`<head>` 内联 3 行脚本读取并在 `<html>` 上设 `data-theme`,防止闪烁(见第 10 章)。
- **语义色仅用于**:成功(下载校验通过)、警示(权限提示)、危险(不做使用)。

---

## 3. 字体系统

**零外部请求**:全部使用系统字体栈,不引入 webfont。中文落 PingFang SC(macOS),西文与数字落 SF Pro / SF Mono(macOS),Windows/Linux 有合理回退。

### 3.1 字体栈

```css
:root {
  /* 西文优先,中文兜底 PingFang,再兜 Windows/Android */
  --font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "SF Pro Display",
               "Helvetica Neue", "PingFang SC", "Hiragino Sans GB",
               "Microsoft YaHei", "Noto Sans CJK SC", sans-serif;
  /* 等宽:eyebrow、数字、代码、kbd */
  --font-mono: ui-monospace, "SF Mono", SFMono-Regular, Menlo, Consolas,
               "PingFang SC", "Microsoft YaHei", monospace;
}
body { font-family: var(--font-sans); }
code, kbd, pre, .num, .eyebrow { font-family: var(--font-mono); }
```

### 3.2 字号阶梯(全部给出 px 与 clamp,按 360~1440 视口)

| Token | 用途 | 字号 | 行高 | 字重 | 字距 |
|---|---|---|---|---|---|
| `display` | Hero H1 | `clamp(40px, 6vw, 64px)` | 1.15 | 600 | 汉字 `0.01em` |
| `h2` | 节标题 | `clamp(28px, 3.6vw, 40px)` | 1.3 | 600 | `0.01em` |
| `h3` | 卡片/卖点块标题 | `20px` | 1.4 | 600 | `0` |
| `h4` | 小标题 | `16px` | 1.5 | 600 | `0` |
| `body-lg` | Hero 副标题、节副标题 | `clamp(16px, 1.6vw, 18px)` | 1.75 | 400 | `0` |
| `body` | 正文、卡片描述 | `15px` | 1.75 | 400 | `0` |
| `small` | 辅助说明 | `13px` | 1.65 | 400 | `0` |
| `caption` | 图注、meta、footer | `12px` | 1.6 | 400 | `0` |
| `num-xl` | 数字故事带大数字 | `clamp(40px, 5vw, 56px)` | 1.1 | 600 | `0` + `font-variant-numeric: tabular-nums` |
| `eyebrow` | 节眉标 | `12px` | 1.4 | 500 | `0.14em`(西文大写);中文版本不加字距,用 `0.08em` |

### 3.3 规则

- **中文标题 letter-spacing 0.01em**(60px 时约 0.6px,视觉上消除大字号汉字的拥挤感);中文正文一律 `0`。
- **数字一律用 mono 栈 + `tabular-nums`**(计数动画滚动时不跳动)。
- **西文 eyebrow 标签全大写 + 0.14em 字距**;中文 eyebrow 不全大写(中文无此概念),直接用 mono 栈 + 主色即可(如 `特性 / FEATURES` 双语形式,中文在前)。
- 加粗只用 400/500/600 三档,禁用 700+(PingFang Semibold 已足够重,Bold 会发闷)。
- 段落最大宽度:正文 `max-width: 65ch`(中文约 34 字/行);副标题 `max-width: 560px`;居中排版的副标题 `max-width: 640px`。

---

## 4. 页面结构

全局栅格:内容最大宽度 **1200px**,左右 padding 24px(≥768px 为 32px,≥1200px 为 48px),12 列,gutter 24px。Section 垂直间距:桌面 **120px**,平板(768–1023)**88px**,手机(<768)**64px**。

页面顺序与锚点:

```
S0 导航(固定) → S1 Hero(#top) → S2 特性网格(#features)
→ S3 深挖卖点区(#engineering) → S4 数字故事带(#numbers)
→ S5 作者故事区(#story) → S6 下载区(#download) → S7 FAQ(#faq)
→ S8 Footer
```

---

### S0 导航(固定顶栏)

- **目的**:品牌露出 + 锚点导航 + 主题切换 + GitHub 入口,滚动时保持可用。
- **布局**:高 **64px**,固定 `position: fixed; top: 0`。1200px 容器内水平排:左 logo(AppIcon 24×24 圆角 6px + 文字 "AISnap" 15px/600 + 版本 badge `v0.1.0`),中间导航链接(特性 / 深挖 / 故事 / 下载,13px,`--text-secondary`,hover 变 `--primary`),右侧主题切换按钮(32×32 图标按钮)+ GitHub 按钮(次级按钮,小号,含 GitHub 图标)。
- **滚动行为**:页面滚动 > 8px 后加玻璃底——`background: var(--glass-bg); backdrop-filter: var(--glass-blur); border-bottom: 1px solid var(--glass-border)`。顶部初始状态无底色无边框(与 hero 融为一体)。
- **移动端(<768px)**:中间链接隐藏,右侧只留主题切换 + 汉堡按钮;汉堡展开为全宽下拉玻璃面板(同导航玻璃参数,圆角底部 16px,链接纵排 16px/48px 行高)。
- **视觉重点**:轻、不抢戏;导航是"工具栏"而非"广告位"。

### S1 Hero(#top)

- **目的**:5 秒内讲清"这是什么、给谁用、下一步做什么",并用真实产品视觉建立可信度。
- **布局**:单列居中。自上而下:
  1. **eyebrow 行**(mono 12px,`--text-tertiary`):`开源 · macOS 14+ · v0.1.0 · 984 KB`——四段用 `·` 分隔,两侧留 24px 短横线装饰(`--border-default`)。
  2. **H1**(display):「截下来,说明白,放心发出去。」三句分三行(每行一个停顿,句号用 `--accent-graphic` 上色,呼应图标橙点)。居中。
  3. **副标题**(body-lg,居中,max-width 640px)。
  4. **CTA 行**:主按钮「下载 AISnap」+ 次按钮「GitHub 查看源码」。两个按钮之间 12px。主按钮右下角跟随 `kbd` 样式小标签 `.dmg · 984 KB`。
  5. **meta 三 chips**:`零第三方依赖` `无遥测无云端` `离线可用`——badge 样式,居中排,间距 8px。
  6. **产品视觉**(距 CTA 行 56px):`dual-layer-demo.png` 用 macOS 窗口 chrome 包装(见组件 5.7),最大宽 1040px,带轻微透视 `transform: perspective(1200px) rotateX(4deg)`,底部渐隐入页面(`mask-image: linear-gradient(180deg, #000 82%, transparent)`)。图下 caption(12px,`--text-tertiary`):「AISnap 开发版真实界面截图(标注、工具栏均为实机功能)」。
  7. **背景装饰**(纯 CSS,z-index -1):① 顶部中央一抹品牌光晕 `radial-gradient(600px 320px at 50% -60px, rgba(91,141,239,0.18), transparent 70%)`;② 全区 40px 网格线背景(`--grid-line`,linear-gradient 双向 repeating),用 mask 自上而下渐隐;③ 左右各一个 200px 的橙色 4% 透明度光斑可省略(默认不做,留为彩蛋位)。
- **间距**:eyebrow→H1 16px;H1→副标题 24px;副标题→CTA 32px;CTA→chips 20px;chips→视觉 56px。Hero 区总 padding-top 160px(含固定导航高度),padding-bottom 0(视觉图贴着下一 section 渐隐)。

### S2 特性网格(#features)

- **目的**:把"最有感知的功能"一屏收齐,允许用户扫读;每卡一个小图标 + 一句话 + 快捷键。
- **布局**:节头(eyebrow `特性 / FEATURES` + H2 + 副标题,居中)+ **9 张卡片,桌面 3 列 × 3 行**(每卡占 4 列),平板 768–1023 两列,手机单列。卡间距(gap)**20px**。
- **卡片内容**(每卡):24×24 内联 SVG 图标(stroke 1.5,`--primary`)→ 标题(h3, 18px)→ 描述(body, `--text-secondary`)→ 可选 kbd 行(如 `⌃ ⌘ A`)。
- **9 张卡**(顺序即视觉权重):
  1. 区域截图(⌃⌘A)
  2. 窗口截图(⌃⌘W,滚轮换选重叠窗口)
  3. 12 个标注工具
  4. 画完还能改(矢量对象)
  5. 智能吸附与箭头附着
  6. 离线 OCR
  7. 取色器(11×11 放大镜)
  8. 贴图 Pin
  9. 历史与导出(30 张 / PNG·JPEG·HEIC / 水印)
- **视觉重点**:第 4 张「画完还能改」是差异化核心,卡片右上角加 `--accent-graphic` 小圆点标记 + hover 时边框变 accent——唯一的点睛卡,其余卡片完全均质。
- **素材**:全部内联 SVG 图标(清单见 5.9),不使用位图。
- **间距**:节头 → 网格 48px;节头内部 eyebrow→H2 12px、H2→副标题 16px。

### S3 深挖卖点区(#engineering)

- **目的**:三个差异化卖点各给足一个"呼吸块",讲人话但允许出现 O(1) 这样的术语——读者是开发者。左右交替的大图文块。
- **布局**:3 个子块,每块 12 列栅格中"文 5 列 + 图 7 列",交替(块 1 文左图右,块 2 图左文右,块 3 文左图右)。块与块之间垂直间距 96px。每块结构:eyebrow(卖点编号 `01 / DUAL-LAYER` 式)→ H2 → 正文(可含 3 条 checklist,check 图标 16px `--success`)→ 可选"对比小字"(如"对比:栅格标注工具画完即定型")。
- **三块内容与素材**:
  - **块 1「双图层命中检测」**:核心叙事是"二十多年前的构想,如今 O(1) 命中、万级对象恒快"。图用 `vibe_images/three-layers_1774681867.png`(等距三层架构插画),直接放在 **#1E2540 容器卡片**内(圆角 16px,内 padding 32px,容器色即插画底色系,暗色模式下近乎无缝;亮色模式下该容器依然用深底——它是"展示窗",像 IDE 主题一样成立)。
  - **块 2「矢量对象,画完还能改」**:叙事"所有标注都是矢量对象:选中、移动、旋转、缩放、撤销;对比一次性栅格标注"。图用**内联 SVG 示意图**(约 640×420):一张抽象"界面线稿"(几个灰色矩形代表 UI)上一支品牌蓝箭头 + 一个矩形标注处于**选中态**(虚线选框 + 8 个控制柄圆点 + 旋转柄),旁边浮动小面板列出"移动 / 旋转 / 缩放 / 撤销 ⌘Z"。全部用 token 色绘制,两主题下自动适配(容器给 `--bg-raised` 底)。不用位图,保证两主题清晰。
  - **块 3「吸附、附着与原图取样」**:叙事"12px 磁吸端点/圆心/角点;箭头附着父对象,父动子随;马赛克读原始像素——不会把已画的标注拍进去"。图用**内联 SVG 微动画**(640×420):一条蓝色箭头的端点靠近矩形角点时出现磁吸圈(12px 半径虚线圆),箭头端点"吸附"动作;下方一个小图演示马赛克区域始终显示原图内容。动画循环 4s,prefers-reduced-motion 时停帧为静态吸附成功态。
- **底部通栏条**(块 3 之后 64px):full-width 横幅卡(`--bg-elevated` 底,圆角 16px,内 padding 32px 40px,左右布局):左文字「整个应用不到 1 MB,零第三方依赖,不联网也能用全套功能」+ 右侧三个小数字 chip(`< 1 MB` / `0 依赖` / `0 遥测`)。
- **视觉重点**:交替节奏 + 每块一个"技术徽章"(mono badge,如 `O(1) HIT-TESTING`),工程感来自这些精确的小标签而不是堆术语。

### S4 数字故事带(#numbers)

- **目的**:用真实开发数字制造"可信的惊讶",并为作者故事区铺垫。
- **布局**:通栏深底 section(`--bg-elevated` #1E2540,上下 padding 88px)。内部 1200px 容器:**6 个数字单元横排**(grid 6 列,手机 2 列 × 3 行)。每单元:大数字(`num-xl`,mono,`--text-primary`,白)→ 4px 高渐变短条(`--gradient-diagonal`,宽 32px)→ 标签(small,`--text-secondary`)。单元间距 32px,之间用 1px `--divider` 竖线分隔(手机隐藏)。
- **6 个数字(口径:v0.1.0 首版)**:`10`(天,从零到可分发)/ `6`(小时,与 AI 的语音交互)/ `123`(次,git 提交)/ `3,164`(行,Swift 代码)/ `0`(个,第三方依赖)/ `984`(KB,DMG 体积)。
- **数字滚动动画**:进入视口时从 0 计数到目标(见动效 6.4),千分位随动。
- **节头**:一行小 eyebrow(`BY THE NUMBERS · 首版 v0.1.0 开发口径`)+ 一句话「没有团队,没有排期,只有碎片时间和一个二十多年前的构想。」(body-lg,居中,`--text-secondary`)。下方 48px 接数字行。
- **视觉重点**:mono 大数字 + 暗底 + 一条橙红渐变点缀(仅 `984 KB` 单元的短条用 accent 渐变,其余用品牌蓝)——呼应"小体积"是最反差点。

### S5 作者故事区(#story)

- **目的**:讲好"不会 Swift 的后端老兵,用 AI 语音结对,十天做出原生 Mac 应用"的真实故事;明确红线——叙事是 **AI 协作开发**,绝不暗示产品含 AI 功能。
- **布局**:12 列:左 7 列文字,右 5 列图组,手机下图上文字下。
  - 左列:eyebrow(`作者故事 / THE STORY`)→ H2「一行 Swift 都没写过的作者」→ **3 段正文**(body,15px,1.85 行高,段间距 20px)→ **pull quote**(左 3px accent 竖线 + padding-left 20px,文字 body-lg 斜体不需要——中文不斜体,用 `--text-primary` + 500 字重):「这个名字里的 AI,记录的是它的出生方式,不是功能列表。」
  - 右列图组(纵向两张,间距 20px):① `docs/discussion-screenshot.png`(作者与 AI 讨论双图层方案的真实对话截图)——用 macOS 窗口 chrome 包装,圆角 16px,**限高 420px、object-fit: cover、object-position: top**(截图 2046×1800 很高,只露顶部最精彩部分);caption「与 AI 讨论双图层命中检测方案的真实记录」。② `vibe_images/late-night-coding_1774681892.png`——直接无容器裸放(其底色 #1E2540 与 section 底一致,暗色模式无缝;亮色模式给它一个 `--bg-elevated` 底 + 圆角 16px 容器),caption「碎片时间的深夜工作台(插画)」。
  - `vibe_images/ai-review-ai_1774681962.png` **备用**:若第三段(Kimi Code Review 提 PR 修 4 个缺陷)需要配图,可在第三段右侧内嵌一张 160px 小圆角图;默认不使用,避免拥挤。
- **背景**:本 section 底色继续用 `--bg-elevated`(#1E2540)与数字带连成一体?——**不连**:在数字带与故事区之间插入 1px `--divider` + 故事区改用 `--bg-raised`,让"数字的冲击"与"故事的温度"分开。暗色下故事区右上角可放一个 8% 透明度的品牌蓝光斑(径向渐变,可选)。
- **视觉重点**:真实对话截图是全页最强的"信任物证",窗口 chrome + 顶部对齐裁切;文字要像深夜随笔,不像新闻稿。

### S6 下载区(#download)

- **目的**:转化。下载按钮、版本信息、以及**必须如实披露**的两件事(ad-hoc 签名、屏幕录制权限)。
- **布局**:居中窄栏(max-width 880px)。节头(eyebrow `下载 / DOWNLOAD` + H2「带走它」)→ 下方左右 2 列(手机纵排):
  - **左列(主转化卡,`--bg-card` 卡片,padding 40px)**:logo 图标 64px(圆角 14px)→ 名称 + 版本 + 体积行(`AISnap v0.1.0 · 984 KB · macOS 14+`,mono 13px)→ 主按钮「下载 AISnap.dmg」(直链 `https://github.com/fengyong/ai-snap/releases/latest/download/AISnap.dmg`,按钮下方 caption「来自 GitHub Releases,更新以仓库为准」)→ 次按钮「查看 Release Notes」(链到 releases 页)。
  - **右列(首次使用说明,两张堆叠小卡,间距 16px)**:
    - 卡 A「首次打开需要两步」(`--warning` 左边框 3px):① 右键点按应用 →「打开」;② 若仍提示,到「系统设置 → 隐私与安全性」点「仍要打开」。附 caption:「AISnap 使用 ad-hoc 签名(个人开发、未购买 Apple 开发者证书),macOS 会提示"无法验证开发者"。这是预期行为,不是安全问题。」
    - 卡 B「需要屏幕录制权限」:首次截图时 macOS 会引导授权「系统设置 → 隐私与安全性 → 屏幕录制」。附 caption:「权限只用于在本机完成截图与标注,画面不会离开你的 Mac。」
- **视觉重点**:诚实感。两张说明卡不是"免责声明角落",而是与下载按钮同等视觉权重的设计组件(图标 + 步骤编号圆点)。
- **素材**:logo 图标(AppIcon 512px 导出版)、`alert` / `shield` 小图标。

### S7 FAQ(#faq)

- **目的**:处理三个必然被问的问题,顺手把"红线"说清楚。
- **布局**:窄栏(max-width 720px)居中,3 条 `<details>` 手风琴(默认全收起)。每条:问题(h4,16px)+ 展开答案(body,`--text-secondary`)。分隔线 1px `--divider`。展开动画 0.24s(高度用 `grid-template-rows: 0fr → 1fr` 技巧或 max-height)。
- **三条**(文案见第 8 章):「AISnap 里有 AI 功能吗?」「为什么提示"无法验证开发者"?」「我的截图会被上传吗?」

### S8 Footer

- **布局**:1200px 容器,上边框 1px `--divider`,padding 48px 0 40px。三列(手机纵排):
  - 左:logo 20px + 「AISnap — 截下来,说明白,放心发出去。」(small,`--text-tertiary`)
  - 中:链接组(GitHub / Releases / Issues / 作者博客(如有),13px,纵排 32px 行高)
  - 右:主题再切换入口(可选)+ 版权行 `© 2026 AISnap · 用 10 天与 6 小时 AI 对话做成`。
- 底部通栏 caption(12px,`--text-tertiary`):「AISnap 与 Apple Inc. 无关联。macOS 是 Apple Inc. 的商标。」

---

## 5. 组件规范

### 5.1 按钮

| 变体 | 底 | 文字 | 边框 | hover | active | 用途 |
|---|---|---|---|---|---|---|
| **主按钮** | `--primary-solid` | `#FFFFFF` 15px/600 | 无 | 底变 `--primary-hover`,上移 1px,阴影 `0 6px 20px rgba(56,98,224,.35)` | 底 `--primary-active`,下压 1px | 下载、核心转化 |
| **次按钮** | 透明 | `--text-primary` 15px/500 | 1px `--border-strong` | 底 `--primary-wash`,边框 `--primary`,文字 `--primary` | 同 hover + 下压 1px | GitHub、次级操作 |
| **幽灵按钮** | 透明 | `--text-secondary` 14px/500 | 无 | 文字 `--primary` | — | 导航链接、次要文字操作 |

- 尺寸:**lg** 高 48px,padding 0 24px,圆角 12px(Hero/下载主 CTA);**md** 高 40px,padding 0 18px,圆径 10px(导航 GitHub);**sm** 高 32px,padding 0 14px,圆角 8px(卡内链接)。
- 所有按钮 `transition: all .16s var(--ease-out)`;`:focus-visible` 加 `--focus-ring`。
- 主按钮内箭头图标 16px 与文字间距 8px。

### 5.2 卡片(特性卡/说明卡)

- 底 `--bg-card`,边框 1px `--border-subtle`,圆角 16px,padding **24px**。
- hover(仅可点卡片):边框 `--border-default` → `--border-strong`,上移 `translateY(-2px)`,阴影 `--shadow-card`,transition 0.2s。纯展示卡不加 hover。
- 卡内图标区与标题间距 12px,标题与描述 8px。

### 5.3 Badge / 芯片

- **meta chip**(hero 三 chips / 数字带小 chip):高 26px,padding 0 12px,圆角 999px,边框 1px `--border-default`,文字 12px `--text-secondary`,底透明。
- **tech badge**(深挖区 `O(1) HIT-TESTING` 类):mono 11px,letter-spacing 0.08em,底 `--primary-wash`,文字 `--primary`,圆角 6px,padding 3px 8px。
- **版本 badge**(导航 `v0.1.0`):同 tech badge 样式,文字 `--text-tertiary`。

### 5.4 kbd 快捷键

```css
kbd {
  font-family: var(--font-mono); font-size: 12px; line-height: 1;
  padding: 4px 7px; border-radius: 6px;
  color: var(--text-primary);
  background: var(--bg-raised);
  border: 1px solid var(--border-default);
  border-bottom-width: 2px;        /* 键帽厚度 */
  box-shadow: inset 0 1px 0 rgba(255,255,255,.04);
}
```
多个键之间 4px 间距(如 `⌃ ⌘ A` 三个独立 kbd);嵌入正文时与文字上下各留 2px、基线对齐 `vertical-align: middle`。

### 5.5 代码块(如需展示 CLI/链接)

- 容器:底 `#0D1120`(两主题一致,代码区永远深色),圆角 12px,边框 1px `--border-subtle`。
- **窗口 chrome**:顶部 36px 条,底 `rgba(255,255,255,.04)`,左侧三个 10px 圆点 `#FF5F57` `#FEBC2E` `#28C840`,圆点间距 8px;右侧可放文件名标签(mono 11px `--text-tertiary`)。
- 代码:mono 13px,行高 1.7,padding 16px 20px,`--text-secondary`,关键字不做语法高亮(无高亮库,保持简单)。

### 5.6 图片与截图容器(窗口 chrome 包装)

用于 hero 截图与作者对话截图:

```css
.shot-frame {
  background: var(--bg-raised);
  border: 1px solid var(--border-default);
  border-radius: 16px;
  overflow: hidden;
  box-shadow: var(--shadow-pop);
}
.shot-frame .titlebar {
  height: 36px; display: flex; align-items: center; padding: 0 14px;
  gap: 8px; border-bottom: 1px solid var(--border-subtle);
  background: linear-gradient(180deg, rgba(255,255,255,.05), rgba(255,255,255,.02));
}
/* 三个圆点用 .dot--close/.dot--min/.dot--zoom,同 5.5 颜色 */
.shot-frame img { display: block; width: 100%; height: auto; }
```

裸图(插画类):圆角 12px,无边框,`box-shadow: 0 8px 32px rgba(0,0,0,.24)` 可选;深夜编码插画在暗色模式下不加任何容器直接融入背景。

### 5.7 节标题格式(全站统一)

```
[eyebrow]  mono 12px  主色(--primary),中文 + " / " + 西文大写(0.14em)
[H2]       clamp(28px,3.6vw,40px) 600 --text-primary
[副标题]   body-lg  --text-secondary  max-width 640px
```
居中节(特性/FAQ/下载)三者均居中;左对齐节(深挖块/故事)均左对齐。H2 前不加装饰条(eyebrow 已足够);深挖块 eyebrow 前加 24px×2px 的 `--gradient-diagonal` 短横条。

### 5.8 分隔

- section 之间优先用背景交替(`--bg-base` / `--bg-raised` / `--bg-elevated`)而非 hr;确需分隔线时 1px `--divider` 通栏。
- 数字带内部单元分隔:1px 竖线 `--divider`,高 48px,垂直居中。

### 5.9 内联 SVG 图标清单(24 网格,stroke 1.5,`stroke="currentColor"`,零外部图标库)

| 图标 | 用于 |
|---|---|
| crosshair(十字准星) | 特性卡 1 |
| window(窗口轮廓) | 特性卡 2 |
| pen-tool(画笔) | 特性卡 3 |
| vector(节点+曲线) | 特性卡 4(点睛卡,可 fill 一半 accent) |
| magnet(磁铁) | 特性卡 5 |
| scan-text(方框+文字线) | 特性卡 6 |
| eyedropper(吸管) | 特性卡 7 |
| pin(图钉) | 特性卡 8 |
| clock-rewind(时钟回退) | 特性卡 9 |
| download / github / sun / moon | 导航、下载 |
| check(16px) | 深挖区 checklist |
| shield / alert-triangle | 下载区说明卡 B / A |
| arrow-right(16px) | 按钮内 |
| corner(取景框 L 角,呼应 logo) | 装饰:eyebrow 两侧、footer |

所有图标 `aria-hidden="true"`,颜色继承 `currentColor`。GitHub 图标用官方 path(公共商标,允许内联使用,保持原轮廓单色化)。

---

## 6. 动效规范

总原则:**入场只做一次,hover 只动 1~2px,循环动画全页不超过 1 处**(深挖块 3 的吸附示意)。

### 6.1 滚动入场

- 工具:原生 `IntersectionObserver`,`threshold: 0.15`,元素进入即触发一次(`unobserve`)。
- 样式:默认 `opacity: 0; transform: translateY(16px)`,进入后过渡到可见,`transition: opacity .5s var(--ease-out), transform .5s var(--ease-out)`。
- stagger:网格内卡片按索引递延 `60ms`(`transition-delay: calc(var(--i) * 60ms)`);hero 元素按 80ms 递延,页面加载即触发(不等滚动)。
- 注意:JS 失败时内容必须可见——默认样式写在 `.js .reveal` 下(即 `<html class="js">` 由脚本第一行添加,无 JS 时无隐藏样式)。

### 6.2 hover 微交互

- 卡片:`translateY(-2px)` + 边框亮化,0.2s。
- 按钮:见 5.1。
- 导航链接:颜色过渡 0.16s + 底部 2px 指示条从 0 → 100% 宽(`transform: scaleX(0→1)`,transform-origin left),0.2s。
- 图片容器:hover 时阴影加深一档(0.24s),禁止 scale 缩放(截图缩放会闪炼)。

### 6.3 平滑锚点滚动

```css
html { scroll-behavior: smooth; }
section[id] { scroll-margin-top: 80px; }  /* 固定导航 64px + 16px 呼吸 */
```

### 6.4 数字滚动计数(数字故事带)

- 触发:数字带进入视口 30% 时统一启动;`prefers-reduced-motion` 时直接显示终值。
- 实现:纯 JS rAF,时长 **1400ms**,缓动 `easeOutExpo`(`1 - Math.pow(2, -10 * t)`)。
- 格式:目标值千分位随动显示(`toLocaleString('en-US')`),`984 KB` 单元同时从 `KB` 后缀;`0` 依赖单元不动画(直接淡入)。
- 结束后不加弹跳。

### 6.5 FAQ 手风琴

展开 0.24s `var(--ease-out)`,`<details>` 的 summary 去默认三角,自绘 chevron 旋转 180°。

### 6.6 主题切换

`data-theme` 切换不加过渡(避免整页闪色);仅给 `body` 加一行 `transition: background-color .2s` 可选,优先无过渡。

### 6.7 prefers-reduced-motion 降级(必须)

```css
@media (prefers-reduced-motion: reduce) {
  html { scroll-behavior: auto; }
  *, *::before, *::after {
    animation-duration: .01ms !important;
    animation-iteration-count: 1 !important;
    transition-duration: .01ms !important;
  }
  .reveal { opacity: 1 !important; transform: none !important; }
}
```
JS 侧:计数动画检测 `matchMedia('(prefers-reduced-motion: reduce)')` 为真时跳过;深挖块 3 的 SVG 循环动画改静态帧(通过 CSS 类控制 `animation-play-state: paused` 于吸附完成帧)。

---

## 7. 响应式

### 7.1 断点(4 档,mobile-first 用 min-width)

| 档 | 断点 | 容器 padding |
|---|---|---|
| 手机 | `< 768px` | 24px |
| 平板 | `768 – 1023px` | 32px |
| 桌面 | `1024 – 1439px` | 40px |
| 宽桌面 | `≥ 1440px` | 48px(容器仍 1200px 居中) |

### 7.2 每档关键变化

| 区块 | <768 | 768–1023 | ≥1024 |
|---|---|---|---|
| 导航 | 链接隐藏→汉堡面板;主题按钮保留 | 同左 | 完整链接 + GitHub 按钮 |
| Hero H1 | 40px,口号三行强制换行 | ~48px | clamp 至 64px |
| Hero CTA | 两按钮纵排满宽(高 48px) | 并排 | 并排 |
| Hero 视觉 | 窗口 chrome 保留,perspective 去掉(正面),max-width 100% | 同左 | 1040px + 4° 透视 |
| 特性网格 | 1 列(9 卡纵排,卡 padding 20px) | 2 列(第 9 卡跨 2 列或留位) | 3 列 × 3 行 |
| 深挖块 | 图上文下(图先出,视觉先到);间距 64px | 保持左右但文 6 列图 6 列 | 文 5 图 7 交替 |
| 数字带 | 2 列 × 3 行;竖分隔线隐藏;数字 40px | 3 列 × 2 行 | 6 列一行 |
| 故事区 | 文上图下;对话截图限高 320px | 同左 | 左文 7 列右图 5 列 |
| 下载区 | 两卡纵排,主按钮满宽 | 两卡纵排 | 左右 2 列 |
| Footer | 三组纵排,左对齐 | 两组一行 | 三列 |

### 7.3 触屏

无 hover 的设备(`@media (hover: none)`):卡片 hover 效果禁用;点睛卡改为常显 accent 边框。

---

## 8. 文案初稿(总负责人终审)

> 语气基准:开发者对开发者的平实陈述。不用"赋能/极致/革命性";数字全部真实;出现快捷键一律用 kbd 符号(⌃ ⌘ A)。

### S1 Hero

- **eyebrow**:开源 · macOS 14+ · v0.1.0 · 984 KB
- **H1**:截下来,说明白,放心发出去。
- **副标题**:AISnap 是一款本地优先的 macOS 截图标注工具,在菜单栏随叫随到。画上去的每个箭头、每处马赛克都是矢量对象——画完还能改,改完再发出去。
- **主按钮**:下载 AISnap(label 尾缀小字:`.dmg · 984 KB`)
- **次按钮**:在 GitHub 查看源码
- **chips**:零第三方依赖 / 无遥测无云端 / 离线可用
- **视觉图注**:AISnap 开发版真实界面截图——标注对象与工具栏均为实机功能。

### S2 特性网格

- **eyebrow**:特性 / FEATURES
- **H2**:该有的都有,而且画完还能改
- **副标题**:常用能力一个不缺,标注始终是可编辑的矢量对象,不是一锤子买卖。

**9 张卡**:

1. **区域截图** — 任何界面,⌃ ⌘ A 直接框选;松手即进标注编辑器。 [kbd: ⌃ ⌘ A]
2. **窗口截图** — ⌃ ⌘ W 捕获窗口;重叠窗口用滚轮换选,不用来回拖移。 [kbd: ⌃ ⌘ W]
3. **12 个标注工具** — 8 种箭头、矩形、椭圆、序号、文字、聚光灯、马赛克、放大镜、贴纸,讲问题够用了。
4. **画完还能改** *(点睛卡)* — 所有标注都是矢量对象:选中、移动、旋转、缩放、撤销。画错不用重来。
5. **智能吸附与箭头附着** — 端点、圆心、角点 12px 磁吸;箭头附着在对象上,对象一动,箭头跟着走。
6. **离线 OCR** — 调用 macOS 系统 Vision 框架,免费、无账号、断网可用,文字不出本机。
7. **取色器** — 11×11 像素放大镜取色,写 UI 走查、复现 bug 报颜色不发懵。
8. **贴图 Pin** — 截图钉在桌面上对照参考;支持点击穿透与透明度调节。
9. **历史与导出** — 最近 30 张随取随用;导出 PNG / JPEG / HEIC,可加水印。

### S3 深挖卖点区

- **eyebrow**:深入一点 / UNDER THE HOOD
- **H2**:三个不太一样的地方

**块 1**
- 编号眉标:`01 / DUAL-LAYER` + tech badge:`O(1) 命中检测`
- **H3**:双图层命中检测,二十多年前画下的草图
- 正文:屏幕内容与标注对象分属两个图层,点击命中在独立图层上以像素级精度完成——复杂度 O(1),标注对象堆到上万个,拾取依然不卡。
- checklist:像素级精确命中,不靠包围盒猜 / 万级对象规模下速度恒定 / 源自作者二十多年前 Turbo C 时代的构想
- 结尾小字:这一方案在仓库 docs 里有完整推演,欢迎来翻。

**块 2**
- 编号眉标:`02 / VECTOR OBJECTS`
- **H3**:矢量标注,画完还能改
- 正文:箭头画歪了?直接选中拖正,还能旋转、缩放、⌘Z 撤销——每一步都活在对象层,直到导出那一刻才落成像素。
- checklist:任意对象可重新选中编辑 / 全量撤销重做 / 导出前所见即所得
- 对比小字:多数截图工具的标注画下即定型,改一笔只能整图重来。

**块 3**
- 编号眉标:`03 / SNAPPING & SAMPLING`
- **H3**:该吸的吸住,该糊的糊对
- 正文:端点、圆心、角点在 12px 内自动磁吸,标注一次到位;箭头可以"长"在对象上,父对象移动时箭头跟随。马赛克直接读取原始像素取样——糊掉的永远是原图内容,不会把你已经画上去的标注拍进去。
- checklist:12px 磁吸端点 / 圆心 / 角点 / 箭头附着父对象,联动不脱靶 / 马赛克原图取样,标注互不污染

**底部通栏条**
- 文案:整个应用不到 1 MB。零第三方依赖,无遥测、无云上传,断网也能用全套功能。
- chips:`< 1 MB` / `0 依赖` / `0 遥测`

### S4 数字故事带

- **eyebrow**:BY THE NUMBERS · 首版 v0.1.0 开发口径
- **引导句**:没有团队,没有排期,只有碎片时间,和一个二十多年前的构想。
- 数字单元(数字 / 标签):
  - `10` / 天,从零到可分发
  - `6` / 小时,与 AI 的语音对话
  - `123` / 次 git 提交
  - `3,164` / 行 Swift 代码
  - `0` / 个第三方依赖
  - `984` / KB,DMG 安装包体积

### S5 作者故事区

- **eyebrow**:作者故事 / THE STORY
- **H2**:一行 Swift 都没写过的作者
- **第一段**:作者是写了十几年的后端工程师,Swift 一行没写过。"双图层命中检测"的构想,最早画在二十多年前 Turbo C 时代的草稿纸上——那时他连"截图标注工具"这个名字都还没想好。
- **第二段**:2026 年 3 月 26 日到 4 月 4 日,他用 Qoder AI 做结对:语音输入讲清思路,AI 负责落成 Swift,他负责评审、决策、拍板。10 天、碎片时间、累计 6 小时语音交互之后,一个可分发的原生 Mac 应用出现在菜单栏里。期间 Kimi 的 Code Review 还提来一个 PR,修掉了 4 个真实缺陷——AI 审 AI 的代码,这件事本身也进了提交历史。
- **第三段**:所以叫 AISnap。名字里的 AI 记录的是它的出生方式:一个不会 Swift 的人,把二十多年前的构想讲给 AI 听,一点点把它带了出来。产品本身没有、也不需要任何 AI 功能——它就是个老老实实的本地截图标注工具。
- **pull quote**:「名字里的 AI,是它的出生方式,不是功能列表。」
- **图注 1**(对话截图):与 AI 推演双图层命中检测方案的真实记录。
- **图注 2**(插画):碎片时间的深夜工作台(插画)。

### S6 下载区

- **eyebrow**:下载 / DOWNLOAD
- **H2**:带走它
- **主卡**:AISnap v0.1.0 · 984 KB · macOS 14+
  - 主按钮:下载 AISnap.dmg
  - 次按钮:查看 Release Notes
  - caption:来自 GitHub Releases;后续更新以仓库 Releases 为准。
- **卡 A「首次打开,需要两步」**:AISnap 目前使用 ad-hoc 签名(个人开发,未购买 Apple 开发者证书),首次打开 macOS 会提示"无法验证开发者"——这是预期行为。① 在"应用程序"里右键点 AISnap,选「打开」;② 若仍被拦,到「系统设置 → 隐私与安全性」,点「仍要打开」。之后可正常启动。
- **卡 B「需要屏幕录制权限」**:截图功能需要 macOS 的屏幕录制权限。首次使用时系统会自动引导你到「系统设置 → 隐私与安全性 → 屏幕录制」勾选 AISnap。画面只在本机完成截图与标注,不会离开你的 Mac。

### S7 FAQ

1. **AISnap 里有 AI 功能吗?**
   没有。名字里的 "AI" 记录的是开发方式——作者通过语音与 AI 结对,把二十多年前的构想落成了 Swift 代码。产品本身是纯本地工具,OCR 用的是 macOS 系统自带的 Vision 框架,同样不联网。
2. **为什么打开时提示"无法验证开发者"?**
   应用使用 ad-hoc 签名而非付费开发者证书,macOS 对所有这类应用都会提示一次。右键 → 打开,或在「系统设置 → 隐私与安全性」里点「仍要打开」即可。你也可以对照 GitHub Releases 页面的校验信息确认来源。
3. **我的截图会被上传吗?**
   不会。截图、标注、OCR 全部在本机完成,应用没有网络上传代码,也没有遥测。整个应用不到 1 MB、零第三方依赖,行为一目了然——源码开放,欢迎审计。

### S8 Footer

- 左:AISnap — 截下来,说明白,放心发出去。
- 中:GitHub / Releases / Issues
- 右:© 2026 AISnap · 10 天、6 小时 AI 对话、123 次提交做成
- 通栏:AISnap 是开源软件,与 Apple Inc. 无关联;macOS 是 Apple Inc. 的商标。

---

## 9. 素材处理

原图均在 `ai-snap/` 仓库内,合计约 6 MB,直接引用会拖垮首屏,必须本地压缩转 WebP(见 10 章),禁止引入外部 CDN 或图床。

| 素材(源路径) | 尺寸/体积 | 使用位置 | CSS 处理 | 优化方案 |
|---|---|---|---|---|
| `Assets/AppIcon-1024.png` | 1024² / 166 KB | 导航 logo、下载卡、favicon | 导航 24px(圆角 6px)、下载卡 64px(圆角 14px) | 导出 3 份:favicon-32.png、apple-touch-icon-180.png、icon-512.png(下载卡与 og:image 用);og:image 用 512 版 + 1200×630 画布合成(可选) |
| `docs/dual-layer-demo.png` | 1560×820 / 1.09 MB | **S1 Hero 主视觉** | 窗口 chrome 包装(5.6),圆角 16px,`--shadow-pop`,桌面端 4° 透视 + 底部 mask 渐隐 | 转 WebP 1280 宽 q80(约 120–180KB),`loading="eager"` + `fetchpriority="high"`(首屏 LCP);提供 640/1280 两档 srcset |
| `vibe_images/three-layers_1774681867.png` | 1152×928 / 1.1 MB | S3 深挖块 1 配图 | 置于 #1E2540 容器卡(圆角 16px,padding 32px) | 转 WebP 960 宽 q80(约 100KB),`loading="lazy"`,`decoding="async"` |
| `docs/discussion-screenshot.png` | 2046×1800 / 1.0 MB | S5 故事区右侧主图 | 窗口 chrome 包装;**限高 420px + object-fit:cover + object-position: top**(原图高,只展示顶部讨论区) | 转 WebP 800 宽 q78(约 90KB),lazy |
| `vibe_images/late-night-coding_1774681892.png` | 1376×768 / 1.6 MB | S5 故事区右侧次图 | 暗色模式裸放(底色 #1E2540 与插画同源,无缝);亮色模式加 `--bg-elevated` 容器 + 圆角 12px | 转 WebP 900 宽 q80(约 110KB),lazy |
| `vibe_images/ai-review-ai_1774681962.png` | 1152×928 / 1.4 MB | 备用(故事第三段小图) | 160px 小圆角图 | 默认不引用;若用,导出 480 宽 WebP(约 60KB) |
| `docs/hero-screenshot.png` | — / 4.6 MB | **不使用** | — | AI 生成科幻风与真实产品气质冲突,排除 |
| `vibe_images/cover_1774681939.png` | — / 1.7 MB | 不使用(简报未授权) | — | — |

**通用规则**:所有 `<img>` 必须带 `width`/`height` 属性(防 CLS);非首屏一律 `loading="lazy" decoding="async"`;`alt` 文案见第 10 章;转换命令 `cwebp -q 80 in.png -o out.webp`(或 `sips -s format webp`,macOS 13+ 支持)。每张 WebP 旁保留同名 PNG 作 Safari 旧版回退可省略(Safari 14+ 已支持 WebP,直接用 WebP 单源)。

---

## 10. 前端实现约束

### 10.1 文件结构(建议多文件,3 个源文件 + 资产)

```
website/
├── index.html      # 全部结构与文案(内联 SVG 图标就地书写)
├── styles.css      # 本规范全部 token 与组件(单文件,不拆分)
├── theme.js        # <4KB:主题记忆 + IntersectionObserver + 计数 + 移动菜单
└── assets/         # icon-512.png, favicon-32.png, apple-touch-icon-180.png,
                    # hero-dual-layer-1280.webp(+640), three-layers-960.webp,
                    # discussion-800.webp, late-night-900.webp
```
不使用构建工具、不使用框架、不使用任何 CDN(字体/图标全内置或系统)。

### 10.2 主题防闪烁(放在 `<head>` 最前,内联)

```html
<script>
  (function(){
    var t = localStorage.getItem('aisnap-theme');
    if (!t) t = matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark';
    document.documentElement.dataset.theme = t;
    document.documentElement.classList.add('js');
  })();
</script>
```
切换按钮更新 `localStorage` 与 `data-theme`,并 `aria-pressed` 反映状态。

### 10.3 性能预算

- HTML + CSS + JS 合计 **< 60KB**(未压缩);图片总量首屏 **< 250KB**、非首屏 **< 400KB**。
- 零阻塞第三方请求(整页请求数 = 本站静态资源数);LCP 元素为 hero 截图,`fetchpriority="high"`。
- 不引 IntersectionObserver polyfill(目标用户浏览器均支持);JS 全部放 `</body>` 前 + `defer`。

### 10.4 可访问性要点

- 对比度:第 2 章组合已验证 ≥ 4.5:1;`--text-tertiary` 只用于 ≥12px 且非关键信息。
- 语义:导航 `<nav>`、主内容 `<main>`、节 `<section aria-labelledby>`、FAQ 用原生 `<details>/<summary>`、数字带用 `<dl>`(dt 标签 / dd 数字)。
- 键盘:所有交互可 Tab 到达,`:focus-visible` 统一 `--focus-ring`;汉堡菜单 `aria-expanded`;主题按钮 `aria-label="切换到亮色/暗色模式"`。
- 图片 alt(直接可用):hero 截图 →「AISnap 截图标注界面:湖景截图上叠加箭头与文字标注,底部为工具栏」;三层插画 →「三层架构等距插画:屏幕层、标注层与命中检测层」;对话截图 →「作者与 AI 讨论双图层命中检测方案的对话记录」;深夜插画 →「深夜工作台插画:桌前电脑屏幕发光」;装饰性图形 `alt=""`。
- `prefers-reduced-motion` 降级见 6.7;skip-link「跳到下载」置于 body 首个元素。
- 双主题 `<meta name="theme-color" media="(prefers-color-scheme: dark)" content="#0A0D18">` + light 版 `#F7F8FB`。
- 语言 `<html lang="zh-CN">`;标题 `AISnap — 截下来,说明白,放心发出去。macOS 本地截图标注工具`;description:「本地优先的 macOS 截图标注工具:矢量标注画完还能改,离线 OCR,零依赖,不到 1MB。」

### 10.5 红线自查(上线前逐条过)

- [ ] 全文无任何"AI 功能/智能识别(除系统 OCR)/AI 增强"表述;OCR 一律表述为"调用 macOS 系统 Vision 框架"。
- [ ] AI 只出现在:开发故事、数字带"与 AI 的语音对话"标签、FAQ 第一条澄清。
- [ ] 下载区两卡(ad-hoc 签名两步 + 屏幕录制权限)在移动端同样完整可见,不折叠进弹窗。
- [ ] 所有数字与仓库一致:10 天 / 6 小时 / 123 次提交(首版)/ 3,164 行 / 0 依赖 / 984 KB;当前规模(47 文件 13,457 行、230 次提交)如引用需标明"当前"。
- [ ] hero 截图为开发版界面,图注如实说明;不使用 hero-screenshot.png。

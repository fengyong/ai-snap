# AISnap 官网单页

AISnap v0.1.0 的产品落地页。无构建、无框架、无外部 CDN,纯静态三件套。

## 本地预览

```bash
cd website
python3 -m http.server 8765
# 打开 http://127.0.0.1:8765/
```

## 文件

| 文件 | 说明 |
|---|---|
| `index.html` | 全部结构与文案,内联 SVG 图标 |
| `styles.css` | 设计 token(暗色默认 + 亮色双主题)、组件、响应式 |
| `theme.js` | 主题记忆 / 滚动入场 / 数字计数 / 移动菜单(<4KB) |
| `assets/` | WebP 压缩图(cwebp -q80)与图标(sips 导出) |
| `design-spec.md` | 设计规范(UI 设计师交付,前端实现依据) |

## 上线前自查

红线清单见 `design-spec.md` §10.5:不宣称 AI 功能、下载区披露 ad-hoc 签名与屏幕录制权限、数字与仓库一致。已全部通过。

## 已知素材限制

- Hero 截图 `dual-layer-demo.png` 为开发版旧界面(当前工具栏已达 15 工具),图注已如实说明;发版前建议补拍当前版本实机图。

import { defineConfig } from "vitepress"

export default defineConfig({
  lang: "zh-CN",
  title: "AutoMAA",
  titleTemplate: ":title · AutoMAA 文档",
  description: "AutoMAA 安装、配置、任务编排与故障排查文档",
  base: "/AutoMAA/",
  cleanUrls: true,
  lastUpdated: true,
  sitemap: {
    hostname: "https://rememorio.github.io/AutoMAA/",
  },
  head: [
    ["link", { rel: "icon", type: "image/png", href: "/AutoMAA/favicon.png" }],
    ["meta", { name: "theme-color", content: "#12aead" }],
    ["meta", { property: "og:type", content: "website" }],
    ["meta", { property: "og:title", content: "AutoMAA 文档" }],
    ["meta", { property: "og:url", content: "https://rememorio.github.io/AutoMAA/" }],
    ["meta", { property: "og:image", content: "https://rememorio.github.io/AutoMAA/og.png" }],
    [
      "meta",
      {
        property: "og:description",
        content: "用 MAA 在 Mac 上安排《明日方舟》多账号日常，按时作战、换班和领奖。",
      },
    ],
    ["meta", { property: "og:image:alt", content: "AutoMAA Logo" }],
    ["meta", { name: "twitter:card", content: "summary" }],
    ["meta", { name: "twitter:title", content: "AutoMAA 文档" }],
    [
      "meta",
      {
        name: "twitter:description",
        content: "用 MAA 在 Mac 上安排《明日方舟》多账号日常，按时作战、换班和领奖。",
      },
    ],
    ["meta", { name: "twitter:image", content: "https://rememorio.github.io/AutoMAA/og.png" }],
  ],
  themeConfig: {
    logo: { src: "/automaa-logo.webp", alt: "AutoMAA" },
    siteTitle: "AutoMAA 文档",
    nav: [
      { text: "首页", link: "/" },
      { text: "开始使用", link: "/guide/installation" },
      { text: "任务配置", link: "/tasks/" },
      { text: "常见问题", link: "/troubleshooting/common" },
      {
        text: "项目",
        items: [
          { text: "社区集成", link: "/integrations/" },
          { text: "参与开发", link: "/development/" },
          { text: "项目关系与致谢", link: "/about/credits" },
          { text: "GitHub", link: "https://github.com/Rememorio/AutoMAA" },
          { text: "下载最新版", link: "https://github.com/Rememorio/AutoMAA/releases/latest" },
          { text: "更新日志", link: "https://github.com/Rememorio/AutoMAA/blob/main/CHANGELOG.md" },
          { text: "MAA 文档", link: "https://docs.maa.plus/zh-cn/" },
        ],
      },
    ],
    sidebar: [
      {
        text: "开始使用",
        items: [
          { text: "下载与安装", link: "/guide/installation" },
          { text: "首次配置", link: "/guide/getting-started" },
        ],
      },
      {
        text: "日常使用",
        items: [
          { text: "执行流程与续跑", link: "/guide/workflow" },
          { text: "每周定时运行", link: "/guide/scheduling" },
          { text: "手机远程访问", link: "/guide/remote-access" },
          { text: "社区集成", link: "/integrations/" },
          { text: "更新应用与 MAA", link: "/guide/updates" },
        ],
      },
      {
        text: "任务配置",
        collapsed: true,
        items: [
          { text: "任务与参数怎么选", link: "/tasks/" },
          { text: "理智作战", link: "/tasks/fight" },
          { text: "公开招募", link: "/tasks/recruit" },
          { text: "基建", link: "/tasks/infrast" },
          { text: "信用与购物", link: "/tasks/mall" },
          { text: "领取奖励", link: "/tasks/award" },
        ],
      },
      {
        text: "排查与参考",
        items: [
          { text: "常见问题", link: "/troubleshooting/common" },
          { text: "游戏更新与人工处理", link: "/troubleshooting/game-update" },
          { text: "数据与配置", link: "/reference/configuration" },
          { text: "安全与隐私", link: "/reference/safety" },
        ],
      },
      {
        text: "参与项目",
        collapsed: true,
        items: [
          { text: "参与开发", link: "/development/" },
          { text: "读取运行状态", link: "/development/remote-status" },
          { text: "文档站维护", link: "/development/docs" },
          { text: "项目关系与致谢", link: "/about/credits" },
        ],
      },
    ],
    socialLinks: [
      { icon: "github", link: "https://github.com/Rememorio/AutoMAA" },
    ],
    search: {
      provider: "local",
      options: {
        translations: {
          button: { buttonText: "搜索文档", buttonAriaLabel: "搜索文档" },
          modal: {
            noResultsText: "没有找到相关内容",
            resetButtonTitle: "清除查询",
            footer: {
              selectText: "选择",
              navigateText: "切换",
              closeText: "关闭",
            },
          },
        },
      },
    },
    outline: { level: [2, 3], label: "本页内容" },
    lastUpdated: { text: "最后更新" },
    docFooter: { prev: "上一篇", next: "下一篇" },
    editLink: {
      pattern: "https://github.com/Rememorio/AutoMAA/edit/main/docs/:path",
      text: "在 GitHub 上编辑此页",
    },
    footer: {
      message: "AutoMAA 是独立社区项目，自动化能力由 MAA / MaaCore 提供。",
      copyright: "源代码与文档采用 MIT License；视觉资产另见仓库声明。",
    },
    returnToTopLabel: "返回顶部",
    sidebarMenuLabel: "文档目录",
    darkModeSwitchLabel: "切换深浅色",
    lightModeSwitchTitle: "切换到浅色主题",
    darkModeSwitchTitle: "切换到深色主题",
    skipToContentLabel: "跳转到正文",
    langMenuLabel: "切换语言",
    externalLinkIcon: true,
  },
})

import { defineConfig } from 'vitepress'

const base = `${(process.env.DOCS_BASE || '/').replace(/\/$/, '')}/`
const siteUrl = 'https://www.ubaa.top'
const siteDescription = 'UBAA 使用指南：北航学生的一站式校园助手'

export default defineConfig({
  title: 'UBAA',
  description: siteDescription,
  lang: 'zh-CN',
  base,
  outDir: '../../dist/docs_site',
  head: [
    ['link', { rel: 'icon', type: 'image/png', href: `${base}favicon.png` }],
    ['meta', { name: 'theme-color', content: '#1976d2' }],
    ['meta', { property: 'og:site_name', content: 'UBAA' }],
    ['meta', { property: 'og:type', content: 'website' }],
    ['meta', { property: 'og:locale', content: 'zh_CN' }],
    ['meta', { property: 'og:image', content: `${siteUrl}/og.jpg` }],
    ['meta', { property: 'og:image:width', content: '1200' }],
    ['meta', { property: 'og:image:height', content: '630' }],
    ['meta', { name: 'twitter:card', content: 'summary_large_image' }],
  ],
  // 每页补上规范地址和分享卡片的标题、描述；页面描述来自 frontmatter 的 description。
  transformHead({ pageData, title }) {
    const path = pageData.relativePath.replace(/(^|\/)index\.md$/, '$1').replace(/\.md$/, '')
    const url = `${siteUrl}/${path}`
    const description = pageData.frontmatter.description || siteDescription
    return [
      ['link', { rel: 'canonical', href: url }],
      ['meta', { property: 'og:url', content: url }],
      ['meta', { property: 'og:title', content: title }],
      ['meta', { property: 'og:description', content: description }],
    ]
  },
  sitemap: { hostname: siteUrl },
  lastUpdated: true,
  cleanUrls: true,
  srcExclude: ['announcements/[0-9]*.md'],
  themeConfig: {
    skipToContentLabel: '跳转到正文',
    sidebarMenuLabel: '目录',
    returnToTopLabel: '返回顶部',
    darkModeSwitchLabel: '外观',
    lightModeSwitchTitle: '切换到浅色模式',
    darkModeSwitchTitle: '切换到深色模式',
    notFound: { code: '404', title: '页面不存在', quote: '请从首页或搜索查找所需内容。', linkLabel: '返回首页', linkText: '返回首页' },
    logo: { src: '/favicon.png', alt: '' },
    nav: [
      { text: '下载', link: '/download' },
      { text: '开始使用', link: '/guide/start', activeMatch: '^/guide/' },
      { text: '功能', link: '/features/', activeMatch: '^/features/' },
      { text: '帮助', link: '/tech/troubleshooting', activeMatch: '^/tech/' },
      { text: '留言与建议', link: '/#community' },
      {
        text: '动态',
        activeMatch: '^/(changelog|announcements)/',
        items: [
          { text: '更新日志', link: '/changelog/' },
          { text: '公告中心', link: '/announcements/' },
        ],
      },
    ],
    // 全站共用一份侧栏：从任何页面进入都看到同一套目录，上一页/下一页也按这里的顺序。
    sidebar: [
      {
        text: '开始使用',
        items: [
          { text: '下载 UBAA', link: '/download' },
          { text: '安装与首次登录', link: '/guide/start' },
          { text: '登录与连接方式', link: '/features/auth-and-connection' },
        ],
      },
      {
        text: '功能',
        items: [
          { text: '功能总览', link: '/features/' },
          { text: '应用截图', link: '/features/screenshots' },
          { text: '桌面命令模式', link: '/features/command' },
        ],
      },
      {
        text: '学习与日程',
        collapsed: false,
        items: [
          { text: '日程与待办', link: '/features/agenda' },
          { text: '课表与考试', link: '/features/schedule-and-exam' },
          { text: '课程', link: '/features/courses' },
          { text: '每日课程', link: '/features/daily-courses' },
          { text: 'SPOC 作业', link: '/features/spoc' },
          { text: '希冀作业', link: '/features/judge' },
          { text: '博雅课程', link: '/features/bykc' },
          { text: '成绩查询', link: '/features/grades' },
          { text: '教学评教', link: '/features/evaluation' },
        ],
      },
      {
        text: '校园生活',
        collapsed: false,
        items: [
          { text: 'iHome', link: '/features/ihome' },
          { text: '北航云盘', link: '/features/bhpan' },
          { text: '校园邮箱', link: '/features/mail' },
          { text: '财务查询', link: '/features/finance' },
          { text: '宿舍查询', link: '/features/dormitory' },
          { text: '空教室查询', link: '/features/classroom' },
          { text: '图书馆座位', link: '/features/libbook' },
          { text: '研讨室预约', link: '/features/cgyy' },
          { text: '阳光打卡', link: '/features/ygdk' },
        ],
      },
      {
        text: '帮助',
        items: [
          { text: '常见问题', link: '/tech/troubleshooting' },
          { text: '留言与建议', link: '/#community' },
          { text: '设置说明', link: '/tech/configuration' },
          { text: '数据与隐私说明', link: '/tech/data-and-privacy' },
          { text: '隐私政策', link: '/tech/privacy-policy' },
          { text: '免责声明', link: '/tech/disclaimer' },
          { text: '参与开发', link: '/tech/contributing' },
        ],
      },
      {
        text: '动态',
        collapsed: true,
        items: [
          { text: '更新日志', link: '/changelog/' },
          { text: '公告中心', link: '/announcements/' },
          { text: '全部公告', link: '/announcements/history' },
        ],
      },
    ],
    outline: {
      label: '本页目录',
      level: [2, 3],
    },
    docFooter: {
      prev: '上一页',
      next: '下一页',
    },
    lastUpdated: {
      text: '最后更新',
      formatOptions: {
        dateStyle: 'short',
        timeStyle: 'short',
      },
    },
    search: {
      provider: 'local',
      options: {
        // 中文按词切分后，“秒传”会拆成“秒”“传”；要求同时命中，避免只含“传”的页面混进结果。
        miniSearch: { searchOptions: { combineWith: 'AND' } },
        locales: { root: { translations: {
          button: { buttonText: '搜索文档', buttonAriaLabel: '搜索文档' },
          modal: { displayDetails: '显示详细列表', resetButtonTitle: '清除搜索',
            backButtonTitle: '关闭搜索', noResultsText: '没有找到相关内容',
            footer: { selectText: '选择', navigateText: '切换', closeText: '关闭' },
          },
        } } },
      },
    },
    socialLinks: [
      { icon: 'github', link: 'https://github.com/BUAASubnet/UBAA' },
    ],
    footer: {
      message: '本软件由学生开发者制作并维护，为第三方工具，与北京航空航天大学官方无任何利益关系。',
    },
  },
})

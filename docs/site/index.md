---
layout: home
title: UBAA
titleTemplate: 北航校园服务一站式助手
description: UBAA 汇集北航课表、作业、课堂回放、校园助手、CLI/MCP、校园邮箱、北航云盘与场馆预约，覆盖手机、平板与桌面六大平台。
hero:
  name: UBAA
  text: 校园服务，集中处理
  tagline: 课表、作业、回放、邮箱、云盘与场馆预约一站直达，内置校园助手与 ubaa-cli / MCP，自动切换直连与 WebVPN。
  actions:
    - theme: brand
      text: 下载 UBAA
      link: /download
    - theme: alt
      text: 快速上手
      link: /guide/start
    - theme: alt
      text: CLI & MCP
      link: /cli/
features:
  - title: 学习与日程
    details: 汇集课表、考试、成绩、SPOC/希冀作业与课堂回放导出，支持桌面小组件、系统日历单向同步和 .ics 导出。
    link: /features/agenda
    linkText: 日程与待办
  - title: UBAA 校园助手
    details: 自配 DeepSeek、通义、OpenAI、Anthropic、Gemini 或 Ollama 等模型，对话查资料、排日程、办业务，写入前确认。
    link: /features/assistant
    linkText: 校园助手
  - title: CLI 与 MCP
    details: 桌面安装包自带独立 ubaa-cli，支持 JSON 脚本自动化，并可作为本机 stdio MCP 服务接入 Claude、Cursor 等客户端。
    link: /cli/
    linkText: CLI 与 MCP
  - title: 校园邮箱与北航云盘
    details: 直连北航邮箱收发、搜索与草稿管理，集中使用北航云盘、图书馆云打印和可选日程云盘同步。
    link: /features/mail
    linkText: 校园邮箱
  - title: 校园生活与场馆预约
    details: 覆盖博雅课程、图书馆座位、北京研讨室与杭州空间预约、空教室、宿舍电费、财务查询和随手拍。
    link: /features/cgyy
    linkText: 场馆与预约
  - title: 自动选路与全平台
    details: 校园网直连与学校 WebVPN 自动切换、无需手动设置，覆盖 Android、iOS、HarmonyOS、Windows、macOS 与 Linux。
    link: /features/auth-and-connection
    linkText: 登录与连接方式
---

<script setup>
import HomeCommunity from './components/HomeCommunity.vue'
import { useRelease } from './components/use_release.js'
useRelease()
</script>

::: info 获取 UBAA
Android、Windows、macOS 和 Linux 安装包可直接[下载](/download)（桌面包内置 `ubaa-cli`）；iOS 版已上架 App Store，HarmonyOS 版已上架 AppGallery。反馈与交流见下方留言区或[交流与建议](/community)。
:::

<HomeCommunity />

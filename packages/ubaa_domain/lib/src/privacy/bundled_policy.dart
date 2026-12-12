// 由 docs/site/tech/privacy-policy.md 生成。
import 'policy.dart';

const bundledPrivacyPolicy = PrivacyPolicyDocument(
  version: 15,
  title: '隐私政策',
  blocks: <PrivacyPolicyBlock>[
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '本政策说明 UBAA 如何处理学校账号、会话、业务数据、模型服务请求、更新与公告请求和产品改进统计。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '生效日期：2026 年 12 月 12 日。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '开发者信息',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '应用名称：UBAA。开发者：BUAASubnet。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: 'UBAA 是学生开发的第三方工具，与北京航空航天大学官方无隶属或授权关系。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '学校账号与业务请求',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '登录所需的账号、密码与验证码用于向学校认证系统验证身份。课表、成绩、作业和预约等请求由设备通过直连或学校 WebVPN 发起，不经过 UBAA 的服务器中转。',
      bold: <(int, int)>[(0, 28)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '登录过程产生的会话与 Cookie 用于后续访问学校系统。选择阳光打卡照片并提交时，照片会上传到学校业务系统。',
      bold: <(int, int)>[(29, 55)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '设备上的保存',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '勾选记住密码后，应用通过设备安全存储保存相应凭据，供后续登录使用。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '应用保留本地会话与配置，以恢复登录和连接状态。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '业务数据可能保存在加密缓存中，用于再次打开或离线查看。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '页面偏好和本地账号信息用于恢复使用状态。外观主题是独立的设备偏好，保存在普通本地偏好存储中，不包含账号凭据，也不随退出或清除账号删除。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '设置页提供缓存清理、退出登录及清除已保存账号等操作，作用范围以操作提示为准。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '可选的模型服务',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '向 UBAA 助手提问或从通知提取日程，需要您自行配置模型服务。 不配置服务也能查看、重命名、删除或清空当前账号的本机历史对话。',
      bold: <(int, int)>[(0, 32)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话的标题和问答按账号以明文保存在本机 SQLite 数据库中，由系统文件权限保护，没有单独加密。 首轮成功后才保存对话。临时对话只在内存中保留本页上下文，离开后清空。默认不向北航云盘同步对话。',
      bold: <(int, int)>[(0, 51)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '助手加密同步默认关闭，与日程同步相互独立。 您在“设置 → 模型服务 → 助手加密同步”中同意启用后，设备会先直连当前账号的北航云盘，检查已有快照。手动同步时，设备把普通对话的标题和完整问答、已保存的个人记忆（包括目标跟进信息、学习经历的课程、学期和收藏标记，以及关闭记忆功能后保留的记录）、更新时间、版本和删除记录在本机加密，再上传到个人北航云盘。问答可能包含您输入或模型复述的校园信息。云盘可见文件大小、随机发布标识、序号和时间。不包含临时对话、草稿、工具原始返回、学校缓存、模型配置、授权或密钥。导入对话后，向模型发送前须重新确认接收方和历史范围。同步不改变记忆开关。',
      bold: <(int, int)>[(0, 21)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '同步密钥由设备独立生成，按账号保存在系统安全存储中。恢复码包含完整密钥，请保密。换设备时，请用同一账号和恢复码核实已有快照。丢失全部密钥和恢复码后无法解密。停用同步会保留本机密钥和两端数据。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '平时删除对话或记忆后，设备会在下次同步时上传删除记录。其他设备同步时也会删除对应内容。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '在“模型服务”中选择“清除本机 AI 数据”，或在同步页选择“仅清除本机”，都会停用助手同步、关闭个人记忆，清除本机对话、个人记忆、模型配置和 API 密钥。应用保留登录状态、本机日程、同步密钥和云盘快照。再次同步可以下载已上传的记录。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '选择“清除本机和云端”会删除本机对话和个人记忆，保留模型配置和密钥。设备向云盘发布加密的删除记录，并将已核实的旧快照移入云盘回收站。其他设备下次同步时会应用删除。日常同步也会将已合并的旧版本移入回收站。回收站内容由云盘管理。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '个人记忆默认关闭。 您可以在“设置 → 模型服务 → 个人记忆”中启用，手动添加或修改偏好、目标和学习经历。记忆按账号保存在本机，类别、主题、来源和正文均加密保存。开关、记录编号和更新时间不加密。即使没有配置模型服务，也能管理个人记忆。',
      bold: <(int, int)>[(0, 9)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '您可以为目标填写期限、进度、状态和提醒选择，为学习经历填写课程名、学期并收藏知识点。这些信息随个人记忆加密保存，不会在引用记忆时自动附加到发给模型的正文中。目标提醒默认关闭，仅在您开启后进入个人记忆页时显示。选择已加载的课程、跟进目标和翻看复习卡片不会发起学校或模型请求。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '启用后，您在普通对话中明确要求记住的本人原话可以直接保存。保存推断内容须逐次确认。您在本机选择本轮参考的类别和主题，并在问题中提及该主题后，所选模型服务最多可收到 1 条匹配的最新记忆正文。查看记忆和选择待删除的记录在本机进行。候选列表和其中的目标进度、期限等信息不会发给模型。管理记忆本身不会向模型服务发送内容。临时对话不读写个人记忆。关闭后停止使用和保存记忆，已有记录仍可查看、删除或清空。清空个人记忆和清空对话互不影响。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '搜索历史对话和个人记忆只在本机进行，搜索词不会发给模型服务。搜索对话正文时，本机数据库只向界面返回匹配的对话编号。点“重新提问”只把原问题放回输入框，不重放工具调用。您可以修改内容，再决定是否发送。助手根据本轮收到的工具卡片或请求显示调用情况，不会额外联网探测模型能力。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在个人记忆管理页编辑或删除单条记忆后，为便于撤销，页面会在内存中暂存修改前的内容。离开该页、保存下一次修改或清空记忆后，不能再撤销。撤销时，原内容按您主动保存的记忆处理。清空全部记忆不能撤销。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '设备通过 HTTPS 加密连接直接向您选择的模型服务发送 API 密钥、模型名称和以下内容：',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '点击“测试连接”时发送示例问题。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '普通对话发送本次提问和该对话最近最多 10 轮完整问答。临时对话发送本次提问和临时上下文。启用日程类校园查询或个人记忆工具时还会发送当前北京时间。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '普通和临时对话均可根据您的提问自动读取成绩、借阅、余额等资料。设备按需向学校查询，模型服务收到业务类型和查询状态。您在本机手动选择资料时，模型服务只收到状态。资料详情和本机筛选框中的文字不发送给模型服务，不写入对话历史。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '日程类校园查询默认关闭。普通和临时对话都可以只允许本轮查询，也可以在“设置 → 模型服务”中编辑当前服务，确认接收方和发送范围后持续允许。关闭“持续允许校园查询”并保存即可撤销。许可只对当前账号和接收方有效，切换服务、更换地址或模型后重置。设备按需向学校查询，向模型服务发送相关日期、时段、课程、考试或作业名称、地点、空教室和数据完整性。自建事项的标题只在本机卡片中显示。卡片不写入对话历史，但回答中复述的内容会随普通对话保存。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '规划复习时，设备根据课表、考试和个人日程计算空档，模型服务可收到建议时段、已有安排的冲突数量、相关考试时间和数据完整性。只有您选择并提交的时段才会加入日程。选择和写入时不再请求模型服务。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '使用课堂问答时，设备向模型服务发送本次问题、复习主题或您自述的疑点，以及在本节资料中检索到的逐字稿、章节、问答或摘要片段和相关时间。设备不发送回放标识和播放地址。这些问答不写入助手历史，不读取或保存个人记忆。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '从通知提取或在助手中创建事项时，发送通知原文或事项正文和当前北京时间，不附带对话历史或个人记忆。改期和删除在本机处理。助手中的操作指令和回执会进入当前对话，标题、时间等信息可能随后续提问发送给模型服务。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通和临时对话都能修改本机日程。导入通知时须确认提取结果。离开临时对话或删除历史不会撤销已执行的操作。开启云盘同步后，相关日程变更也会同步。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '办理学校业务时，模型只提议操作类型。 在普通或临时对话中点“办理”，应用会单独打开一个空白输入框。发送后，所选模型服务会收到这一次输入的文字，不附带原有草稿、历史对话、个人记忆或校园查询结果。请只描述要办的事，不要在消息中填写个人信息、文件路径、分享链接、提取码或验证码。办理消息和回执不写入对话历史，也不参与助手同步。',
      bold: <(int, int)>[(0, 18)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '您在本机选择目标、填写表单，按提示扫码、提供位置或选择照片。应用按业务需要把相关信息交给学校系统，不把候选列表、表单内容、位置、照片、扫码结果或办理回执传给模型服务。选择“文件办理”可直接操作，不请求模型。下载、预览和保存使用您选择的文件和系统位置。提交文件作业、上传到北航云盘或云打印时，文件会发送到相应的学校服务。文件内容、文件名、路径、分享链接和提取码不会通过这些操作发给模型服务。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '即使开启“全部权限”，也需要您选择本次操作的目标。提交文件作业、永久删除云盘文件、取消分享和删除打印任务或扫描件仍须确认。停止等待不能撤销已提交的操作。结果未知时请先核对，应用不会自动重复提交。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '换用其他服务续聊时，应用会显示服务名称、主机和将要发送的消息范围。 您可以查看这些消息。导入的对话也需要确认。若确认前对话内容发生变化，您需要重新查看并确认。同意后，新服务取代原服务成为这段对话的接收方。换回原服务也要再次确认。拒绝时不发起模型请求，不改变授权，也不删除记录。',
      bold: <(int, int)>[(0, 33)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '模型配置和 API 密钥按账号保存在本机系统安全存储中。操作权限默认为“逐条确认”。启用“全部权限”后，助手可在您明确要求的任务范围内自动执行已支持的写入。授权持续有效，您可随时在“设置 → 模型服务”中改回“逐条确认”。这项权限不代替更换对话接收方、允许发送校园查询摘要或保存推断记忆时的确认。更换服务地址须输入新密钥，原授权不沿用。删除服务、更换地址或切换模型都保留本机历史。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '模型服务能读取收到的内容。服务商是否加密保存云端数据、如何使用和保留多久，取决于该服务的政策。删除本机数据不会删除服务商已收到的内容。请勿输入密码、验证码或无关的个人信息。UBAA 的应用服务器不中转模型请求，产品改进统计不包含模型密钥、消息、回答或个人记忆。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '本次运行诊断',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '本地诊断保存最近七天内最多 100 条错误记录，用于定位读取、提交和启动的失败阶段和原因。完整诊断报告和本地错误编号不会自动上传。反馈问题前请检查拟发送的文字和截图。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '更新检查与公告',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '支持应用服务的版本仅在您同意本政策后请求更新信息和公告。请求只发送接口版本、应用版本、设备平台和分发渠道，不携带安装 ID、用户标识或学校 Cookie，也不计入产品改进统计。关闭统计不影响更新检查和公告。旧版已保存的基础模式不发送此类请求。公告已读记录仅保存在本机。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '产品改进统计',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '首次使用或政策升级后，您需要阅读并同意本政策才能登录或恢复会话。不同意时无法登录使用。支持应用服务的版本在您首次同意后默认开启产品改进统计，您可以随时在设置中关闭；政策升级后重新同意时保留您此前在设置中的开关状态（此前已关闭的继续保持关闭）。旧版已保存的基础模式保持关闭，除非您在设置中主动开启。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '我们使用以下数据监测学校接口可用性、定位缺陷、改进功能，并统计使用人数和年级分布：',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '随机生成的安装 ID，用于区分安装和处理删除请求。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '根据已确认的学校账号在设备上计算的学号派生标识、年级类型和入学年份。无法识别年级时记为未知。派生标识用于跨设备去重，仍属于个人信息。',
      bold: <(int, int)>[(0, 34)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '平台、分发渠道、版本和使用方式（图形界面或命令模式）。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '按校园日期汇总的功能打开、读取和写入次数、网络连接方式、结果、稳定错误码及分类、耗时区间和有限的内部报错位置。只有您主动进入功能页才计一次打开。崩溃只记录异常类型或固定的 panic 错误码，以及符合规则的一处内部报错位置（如果有）。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '按分钟汇总的登录发起、成功、失败次数，各功能的打开次数，以及按结果统计的功能加载次数，用于查看一天中的使用曲线。设备只上传“当天第几分钟”和次数；服务端把所有设备的次数按分钟、平台和渠道合并保存，不保存安装 ID、用户标识或版本。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '错误统计还可以附带应用内部报错位置、失败阶段与原因、HTTP 状态、响应长度与类别、JSON 字段类型和解析行列。上游业务码只保留有界数字；业务提示只保留经过逐字确认不含个人数据的固定说明。未知错误正文、业务字段值和响应全文不上传。相同错误维度只保留最新样本，服务端样本保留 14 天。公开看板仅展示汇总，安全诊断样本仅供授权维护者查看。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '统计不会上传学号原文、姓名、密码、验证码、Cookie、Token、URL、HTTP 正文、课程、成绩、文件名、照片、位置、诊断报告、本机路径、完整堆栈或异常消息。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '统计数据的处理与保存',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '统计数据通过 HTTPS 直接传输给 UBAA 维护者位于中国大陆的服务器，并在该服务器上处理和保存。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '设备在本地按固定域前缀对标准化后的学号计算 SHA-256。接收统计的服务用独立密钥对收到的派生标识再计算 HMAC-SHA256，数据库只保存第二次计算得到的标识。客户端网络地址只在内存窗口和网关层临时用于限流，UBAA 的统计数据库与关闭访问日志的应用服务不持久化保存 IP 地址。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '活跃明细保留 13 个月，功能、错误和耗时明细保留 90 天，按分钟汇总的次数保留 30 天。用于去重的批次记录保留 14 天，删除标记保留 30 天。没有安装 ID 或用户标识的汇总数据长期保留。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '关闭统计与数据请求',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在设置中关闭“产品改进统计”会停止收集和上传，并清空设备中尚未确认上传完成的数据。已上传的数据按上述保留期处理；如需提出撤回或删除请求，请通过下方联系方式联系维护者。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '已上传明细按安装 ID 区分。未定稿的汇总会在后续计算中反映明细删除；已定稿的汇总没有安装 ID 或用户标识，保留原值。按分钟汇总的次数同样没有安装 ID 或用户标识，无法按设备删除，会在 30 天后自动清除。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '如您此前要求删除统计数据，应用会继续发送删除请求直到完成。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '联系维护者',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '请通过 UBAA 项目的 GitHub Issues（https://github.com/BUAASubnet/UBAA/issues） 联系维护者。维护者在 15 个工作日内答复并处理查阅、复制、更正、删除个人信息及撤回同意的请求。请勿在公开渠道发布账号、密码、验证码、预约门锁信息或个人资料。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          'UBAA 不提供独立账号注册。选择“退出并清除本机数据”会删除当前账号的本机凭据、会话、学校缓存、模型服务配置、API 密钥、助手同步密钥、全部本机对话和个人记忆，不删除北航云盘快照。本机日程与待办数据独立保存，退出或清缓存不会自动删除，如需删除请在日程设置中单独清除。已上报的服务端统计明细按上述保留期处理；如需删除或撤回，请通过上方联系方式联系维护者处理（此前已发起的删除请求会继续由应用重试至完成）。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '文档网站',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '文档网站无需学校账号，不提供校园登录表单。访问网站时，托管与网络服务商可能按其服务规则处理访问日志；这与应用中的学校登录和业务数据处理分别发生。',
    ),
  ],
  changes: <String>[
    '说明普通和临时对话的保存方式、个人记忆的加密与撤销，以及更换模型服务时如何授权。',
    '说明校园查询、复习计划、课堂问答和日程操作会向模型服务发送哪些信息。',
    '说明本机搜索、重新提问和工具能力判断的范围，以及如何单独清除本机 AI 数据。',
    '增加可选的助手加密同步，说明北航云盘接收的内容、恢复码和删除范围。',
    '说明目标跟进和跨课程复习使用的学习信息、加密方式及提醒范围。',
    '说明本机资料如何自动查询，以及如何为当前模型服务单独授予和撤销校园查询的持续许可。',
    '说明单笔业务和文件办理中，哪些信息发给模型服务，哪些由设备直接交给学校或系统。',
  ],
);

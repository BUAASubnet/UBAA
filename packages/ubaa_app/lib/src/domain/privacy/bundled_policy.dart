// 由 docs/site/tech/privacy-policy.md 生成。
import 'policy.dart';

const bundledPrivacyPolicy = PrivacyPolicyDocument(
  version: 31,
  title: '隐私政策',
  blocks: <PrivacyPolicyBlock>[
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '本政策说明 UBAA 如何处理学校账号、会话、业务数据、通知与提醒、模型服务请求、更新与公告请求和产品改进统计。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '生效日期：2027 年 1 月 2 日。',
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
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '绑定校园邮箱后，收发邮件请求由设备直连北航官方邮箱服务器（imap.buaa.edu.cn:993 / smtp.buaa.edu.cn:465），不经过 WebVPN 或 UBAA 的服务器中转。邮箱认证失败仅影响邮箱绑定，不会触发学校统一认证重登。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '设备上的保存',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '应用在系统安全存储中保存已登录账号索引、各账号独立主密钥以及对应的学校登录凭据、校园邮箱客户端专用密码、模型 API 密钥、云端同步恢复密钥和通知数据库密钥。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '支持多账号本机保存与切换：登录成功后默认保存凭据并在登录页展示已保存账号列表，点击账号即可内部认证登录（密码不回填到可见输入框）；同规范化学号重新登录会复用既有账号目录。不再提供单独的“记住密码”或“自动登录”复选框。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '每个已保存账号拥有独立的随机目录，其中分别保存加密会话、统一认证加密的学校业务查询缓存、账号偏好与本地日程（含加密的私有偏好及成绩基线），以及对对话标题、问答正文与个人记忆实行列级认证加密的助手对话与个人记忆数据库。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '绑定校园邮箱后，客户端专用密码保存在本机系统安全存储中；启用校园邮箱新邮件后台提醒时，会密封写入本机后台通知授权包；若您主动开启北航云盘加密同步，还会经您的同步口令端到端加密后同步至个人北航云盘，始终不会上传到 UBAA 服务器。内嵌引导页产生的 Webmail 会话 Cookie 与网页存储会在绑定完成、取消或退出时立即清理。加密缓存仅保存文件夹列表与收件箱首屏快照，不落盘单封邮件正文。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '若系统安全存储不可用，应用会降级为纯内存临时模式：不在磁盘创建账号数据库，不保存凭据与会话，也不启用桌面小组件或本地/后台通知，退出或关闭应用后临时状态即被丢弃。',
      bold: <(int, int)>[(17, 24)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text: '移动端课表小组件仅在应用沙盒（iOS 为排除备份的 App Group 目录）内保存不含账号凭据的课表展示快照，不使用共享钥匙串。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '外观主题模式（浅色/深色/跟随系统）保存在设备级普通本地偏好存储中，不包含账号凭据，退出登录后保留在本机；用于冷启动渲染的主题色副本会在退出登录或移除账号时清除。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '设置页与登录页提供缓存清理、退出登录及移除账号（清除本机数据）等操作，作用范围以操作提示和下文“联系维护者”中的清理边界为准。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '本地定时提醒与可选后台通知',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '移动端（Android、iOS、HarmonyOS）默认开启本地定时提醒与后台动态推送（仅在设备授予系统通知权限后生效；若拒绝系统通知权限，不生成后台授权包也不执行后台轮询），用户可随时在「通知与提醒」设置中逐项或一键关闭；桌面端和纯内存临时模式不启用通知功能。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '本地定时提醒：应用根据本机课表、考试、自建日程、作业截止时间、博雅、场地与图书馆预约/借阅及阳光打卡状态，在设备本地排期系统定时提醒（支持自定义提前提醒时间；鸿蒙设备未授予后台代理提醒权限时，可自动降级为同步系统日历事件提醒）。本地提醒不向 UBAA 服务器发送任何数据。',
      bold: <(int, int)>[(0, 6)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '独立加密的后台通知授权与状态库：设备授予系统通知权限且任一后台动态推送处于开启状态时，应用会使用平台安全存储保护的独立密钥（与桌面小组件彻底隔离）将最小后台轮询授权密封保存至本机后台通知授权与状态库，并仅使用独立通知数据库密钥访问隔离的加密通知状态库。后台轮询进程不打开前台用户库，也不读取应用安全存储。',
      bold: <(int, int)>[(0, 15)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '零 SSO 后台源（默认开启）：“校园邮箱新邮件”与“宿舍低电量提醒”默认开启（可随时单独关闭），设备在后台分别直连北航官方邮箱 IMAP 服务器或公开宿舍电表接口执行增量检查，不触发学校统一身份认证（SSO）。校园邮箱支持按发件人静音提醒（本机加密偏好，可随北航云盘同步）。',
      bold: <(int, int)>[(0, 15)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '普通 SSO 后台源（默认开启，仅在持有有效本机凭据时生效）：当当前账号持有有效本机凭据且设备已授予系统通知权限时，“新出成绩与作业动态”默认开启（可随时单独关闭），应用会在后台授权包中写入学校账号凭据，在独立内存中以普通 SSO 静默检查成绩与 SPOC/希冀作业动态。Android、iOS 与 HarmonyOS 后台遇图形验证码时均可能使用内置本地模型离线识别；遇认证异常时暂停后台重试，避免反复尝试登录（不删除前台凭据）；若前台确认密码失效、关闭该开关、关闭总开关、退出登录、切换账号或移除账号，应用会立即剥离或吊销后台 SSO 授权。',
      bold: <(int, int)>[(0, 30)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '锁屏隐私、免打扰与立即吊销：通知的锁屏内容预览控制与免打扰时段交由操作系统原生通知设置管理。关闭全部后台开关、退出登录、切换账号或移除账号时，应用会立即吊销并删除后台通知授权与状态库以及通知数据库密钥（仅关闭全部后台开关时保留已排期本地提醒；关闭通知总开关、退出登录、切换账号或移除账号时同时取消全部已排期本地提醒）。',
      bold: <(int, int)>[(0, 13)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '可选的模型服务',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '您可以在设置中按账号启用或关闭校园助手。关闭后，助手停止发起新任务，保留已有配置、授权和本机记录。重新启用时，请核对当前接收方和授权范围。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '保存模型服务即授权助手按需读取当前账号的校园资料，并将对话上下文和完成任务所需的信息发送给该服务。删除服务即撤销该授权。 新建服务或更换地址时，应用会显示服务地址和资料范围。点“同意并启用”才会保存。',
      bold: <(int, int)>[(0, 60)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '设备直接连接您选定的模型服务，按请求发送该服务的 API 密钥、模型名称和所需内容。 支持 HTTPS 和 HTTP 服务地址（外部服务建议使用 HTTPS，使用 HTTP 时传输内容不加密）。UBAA 的应用服务器不中转模型请求。学校登录凭据不提供给模型。模型由您自行选择和配置，发送内容由您自行把握。',
      bold: <(int, int)>[(0, 42)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '点击“获取模型列表”会向所填地址请求可用模型。点击“测试连接”会发送极简合成测试图像与示例问题（不发送对话、记忆或校园资料），并附带算术工具说明，可能产生费用。两项操作都会使用您为该服务提供的密钥。保存的连接检测结果用于选择回答方式。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '服务商能读取收到的内容。是否在云端保存、如何使用、是否加密和保留多久，取决于服务商的政策。删除本机数据不能收回已发送的内容。产品改进统计不包含模型密钥、消息、回答或记忆正文。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '提问、历史和更换接收方',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在对话中，模型服务会收到您发送的问题原文和本次对话近期的相关问答上下文。 较长的历史可能只发送部分轮次或折叠较早的工具正文。提问中写明的姓名、课程、文件名等也会随原文发送。工具按需使用当前北京时间。同一问题可能因工具调用和后续分析而多次发给该服务，每次请求都可能产生费用。',
      bold: <(int, int)>[(0, 36)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '对话的标题、问答和相关记录按账号保存在本机加密的助手数据库中，由各账号独立主密钥派生的密钥实行列级认证加密，并受应用沙箱或系统文件权限保护。 其中包括查询校园资料时的问答。设备随问答记录每轮模型调用次数。缩短发送给模型的上下文不会删除原问答。',
      bold: <(int, int)>[(0, 70)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '模型可按需检索当前账号下的过往对话标题与问答正文，以衔接此前讨论过的主题。执行回执卡片保存各项操作的序号、结果状态和记录时间。已有的历史卡片还可能包含资料类别、查询条件、名称、日期、时段、余量及供复查的事项标识和版本。删除对话会一并删除关联，不会删除事项。',
      bold: <(int, int)>[(0, 24)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '重新打开时，卡片显示的是当时的记录。复查原事项只更新当前页面的显示，不发送给模型，不重新办理。卡片摘要和事项关联不随续聊发送。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '删除模型配置、更换地址或切换模型不会删除历史。即使没有可用服务，您也可以在本机浏览、搜索、重命名、删除或清空本账号的历史。搜索词不发给模型。点“重新提问”只把原问题放回输入框，不重放操作。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在同一账号下切换模型服务后继续提问，应用会将问题和上述范围内的历史问答直接发给当前已授权的服务，不再另行确认。 若不希望新服务收到已有问答，请新建对话。服务配置和 API 密钥按账号保存在系统安全存储中。更换地址不沿用原密钥和授权。',
      bold: <(int, int)>[(0, 55)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '公开资料和应用操作',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在聊天中查询公开资料或应用状态时，模型服务可收到问题、上下文和相关资料摘要。打开页面、修改偏好、清理学校查询缓存、播放课堂或导出日历时，应用在本机调用对应功能，可向模型返回操作状态，不发送播放地址或日历文件。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '打开项目、反馈或用户群等固定外链时，设备会请求系统浏览器访问对应网站，不在链接中附加学校账号或对话。导出日历会在您选择的位置保存未加密的日历文件，可能含有课程、地点和个人安排。请妥善保管。',
      bold: <(int, int)>[(64, 72)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '校园资料、日程和课堂学习',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '对话可按需向模型服务提供校园资料，包括财务收入、体测与健康信息、云盘和文件内容，无需按资料类别或轮次再次确认。 模型还可收到课程、考试和自建日程标题、日期、时段、地点、作业期限及正文、成绩、余额、书名、应还日、剩余续借次数、场地名称、可约情况、预约详情，以及资料来源、完整程度和临时引用。',
      bold: <(int, int)>[(0, 55)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '应用仅阻止学校登录凭据、当前模型服务的 API 密钥与内部协议字段意外进入模型工具结果，不对您主动输入的对话正文或外部文本做启发式内容审查。聊天中的 Markdown 不加载外部图片，也不打开外部链接。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '安排复习或根据聊天文本创建日程时，设备根据课表、考试、本机日程与待办和适用的场地预约计算空档。模型可根据空档和您的要求拟定或调整草稿。设备检查冲突，您确认后才写入日程。开启日程同步后，相关变更也会同步。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '在对话中查询课堂回放时，助手按需读取该课节的摘要、章节、问答、逐字稿与课件时间轴，并可按需将您所选的少量幻灯片图片（不发送完整课件或播放地址）发送给当前支持视觉的模型识字。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '仅在您主动绑定校园邮箱并触发校园助手查询、阅读或撰稿时，相关邮件摘要、正文或所选附件才会按需发往您自行配置的模型服务。 未绑定或未触发相关请求时不会发送邮件内容。助手读取邮件不改变已读状态，发送邮件或保存草稿前需经您确认；邮件中的远程图片默认阻断。',
      bold: <(int, int)>[(0, 59)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '办理事务与操作权限',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在聊天中委托学校业务时，原话和上下文随对话发送。 设备在本机核对操作对象和当前资格。模型服务可收到操作序号、工具名称、逐项办理状态和已核实的回执引用。应用可以根据回执中的实际预约时间或新应还日计算提醒时间。',
      bold: <(int, int)>[(0, 24)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '对话保存您发送的原话、模型回答和本机办理状态摘要。 问答可能包含课程名、书名、文件名等信息，可能在续聊或检索历史时发给当前已授权的服务。详细学校回执不写入聊天历史。',
      bold: <(int, int)>[(0, 25)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '需要选择文件、提交作业或上传打印文档时，请前往对应业务页。办理时填写的表单、照片、扫码结果、验证码和学校回执详情不作为工具结果发给模型。设备按业务需要将相应信息交给学校。下载课件、作业附件、本人提交的文件或云盘资料时，设备向对应学校服务请求文件。提交文件作业、上传北航云盘或云打印时，文件发给相应学校服务。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '模型服务的只读授权不包括学校办理与日程写入。 助手办理学校业务、创建或修改日程与待办、导出日历、分享或删除云盘文件等操作，都需在本机核实对象并向您展示具体内容和后果，经您确认后才会执行。例如，续借会消耗一次续借机会。',
      bold: <(int, int)>[(0, 22)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '永久删除云盘文件、取消分享、删除待打印任务或扫描件须本人确认。 批量评教、批量文件操作和添加多项复习日程时，您可以一次核对并确认清单，设备逐项检查。',
      bold: <(int, int)>[(0, 31)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '确认办理不能代替系统授权、现场扫码或本人验证。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '对话中的操作都可能实际改变日程或学校记录。请以本机显示的执行回执和对应业务记录为准。模型回答或工具调用结束不表示提交成功。停止等待或删除历史不会撤销已执行的操作。结果未知时请先核对，应用不会自动重复提交。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '个人记忆',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '个人记忆按账号保存在本机加密的助手数据库中，由各账号独立主密钥派生的密钥实行列级认证加密，并受应用沙箱或系统文件权限保护，不设独立开关与分类。 助手在对话中会静默维护您的长期偏好、习惯、目标或背景信息，并在每轮请求中动态注入最近的个人记忆窗口，超出部分由模型按需检索。',
      bold: <(int, int)>[(0, 71)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '您可随时在“个人记忆”页面查看、搜索、添加、编辑、删除或清空记忆，无须配置模型。管理页的搜索在本机进行。清空记忆和清空对话互不影响。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在个人记忆管理页编辑或删除单条记忆后，为便于撤销，页面会在内存中暂存修改前的内容。离开该页、保存下一次修改或清空记忆后，不能再撤销。清空全部记忆不能撤销。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '桌面命令与外部客户端',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '桌面命令行程序 ubaa-cli 使用独立的资料目录与系统安全存储，与图形界面互不共享登录状态、缓存和本机日程。',
      bold: <(int, int)>[(0, 56)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在终端登录 ubaa-cli 并通过 ubaa-cli mcp serve 接入本机 MCP 客户端后，该客户端可执行与命令行一致的全部校园读写和本机日程操作（包括查询课表、成绩、日程、云盘、邮件以及提交预约、选退课、发信或删除文件等），UBAA 不提供分域授权或服务端二次确认。操作审批与外发范围由您使用的客户端控制，客户端可能将工具返回结果发送给外部模型服务；学校密码和邮箱专用密码不会随工具结果返回，但已通过工具提供的业务数据无法撤回。如需停止客户端访问当前账号，请在终端执行 ubaa-cli auth logout 并在客户端中移除该服务配置。',
      bold: <(int, int)>[(52, 79), (119, 139)],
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
          '本地诊断保存最近七天内最多 100 条错误记录，用于定位读取、提交和启动的失败阶段和原因。用户主动导出完整诊断报告时，应用会遮蔽认证凭据、签名链接、验证码与当前账号的直接个人标识（如姓名、学号等），保留排查问题所需的错误详情、业务字段与页面正文。完整诊断报告和本地错误编号不会自动上传。反馈问题前请检查拟发送的文字和截图。',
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
          '支持应用服务的版本仅在您同意本政策后请求更新信息和公告。请求只发送接口版本、应用版本、设备平台和分发渠道，不携带安装 ID、用户标识或学校 Cookie，也不计入产品改进统计。关闭统计不影响更新检查和公告。公告已读记录仅保存在本机。',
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
          '首次使用或政策升级后，您需要阅读并同意本政策才能登录或恢复会话。不同意时无法登录使用。支持应用服务的版本在您首次同意后默认开启产品改进统计，您可以随时在设置中关闭；政策升级后重新同意时保留您此前在设置中的开关状态（此前已关闭的继续保持关闭）。',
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
      text: 'UBAA 不提供独立账号注册。图形界面与桌面命令 ubaa-cli 的账号和本机数据相互独立，任一端退出或切换账号不影响另一端。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通退出登录会清除当前活跃的加密会话、立即吊销并删除后台通知授权与状态库、通知数据库密钥、全部已排期本地提醒、桌面小组件快照及内嵌网页数据，同时在已保存账号列表中保留该账号的本机凭据、自建日程、偏好、缓存、成绩基线、模型配置、对话历史与个人记忆，以便快速切回。清理缓存仅清除学校业务查询缓存中可重新获取的数据。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在设置中选择“退出并清除本机数据”或在登录页选择“移除该账号”后，UBAA 除执行上述退出清理外，还会永久删除该账号在系统安全存储中的全部凭据与密钥、托管系统日历以及该账号本机目录（含自建日程、本机待办、账号偏好、缓存、成绩基线、模型配置、全部本机对话与个人记忆）。学校服务器上的数据和北航云盘备份不受影响。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '已上报的服务端统计明细按上述保留期处理；如需删除或撤回，请通过上方联系方式联系维护者处理（此前已发起的删除请求会继续由应用重试至完成）。',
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
    '升级本机加密存储与多账号管理：支持多账号隔离保存与快速切换，安全存储不可用时降级为纯内存临时模式。',
    '调整移动端提醒与后台推送策略：授予系统通知权限后默认开启本地定时提醒与后台动态推送（含三端本地离线验证码识别），可随时逐项或一键关闭。',
    '改用系统原生锁屏隐私与免打扰设置，新增校园邮箱按发件人静音提醒（本机加密偏好，可随北航云盘同步），并精简政策正文中的内部实现细节。',
  ],
);

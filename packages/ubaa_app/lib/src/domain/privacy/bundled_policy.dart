// 由 docs/site/tech/privacy-policy.md 生成。
import 'policy.dart';

const bundledPrivacyPolicy = PrivacyPolicyDocument(
  version: 29,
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
      text: '生效日期为 2026 年 12 月 29 日。',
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
          '绑定校园邮箱后，客户端专用密码仅保存在本机系统安全存储中，不会上传到 UBAA 服务器，并随退出登录或切换账号清除；内嵌引导页产生的 Webmail 会话 Cookie 与网页存储会在绑定完成、取消或退出时立即清理。加密缓存仅保存文件夹列表与收件箱首屏快照，不落盘单封邮件正文。',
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
          '点击“获取模型列表”会向所填地址请求可用模型。点击“测试连接”会发送示例问题、算术工具说明和一张 1×1 像素的合成图片，一次测试最多发起 4 次请求，可能产生费用。两项操作都会使用您为该服务提供的密钥，不发送对话、记忆或校园资料。保存的连接检测结果用于选择回答方式。',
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
          '在对话中，模型服务会收到您发送的问题原文和本次对话最近最多 10 轮问答的内容。 较长的历史可能只发送部分轮次或折叠较早的工具正文。提问中写明的姓名、课程、文件名等也会随原文发送。工具按需使用当前北京时间。同一问题可能因工具调用和后续分析而多次发给该服务，每次请求都可能产生费用。',
      bold: <(int, int)>[(0, 40)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '对话的标题、问答和相关记录按账号以明文保存在本机 SQLite 数据库，由应用沙箱或系统文件权限保护，没有单独加密。 其中包括查询校园资料时的问答。设备随问答记录每轮模型调用次数。缩短发送给模型的上下文不会删除原问答。',
      bold: <(int, int)>[(0, 58)],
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
          '在对话中查询课堂回放时，助手按需读取该课节的摘要、章节、问答、逐字稿与课件时间轴，并可按需将所选 1 至 3 页幻灯片图片发送给当前支持视觉的模型识字（不发送完整课件、课件链接或播放地址）。',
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
          '个人记忆按账号以明文保存在本机 SQLite 数据库中，由应用沙箱或系统文件权限保护，不设独立开关与分类。 助手在对话中会静默维护您的长期偏好、习惯、目标或背景信息，并在每轮请求中动态注入最近的个人记忆窗口，超出部分由模型按需检索。',
      bold: <(int, int)>[(0, 53)],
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
      text:
          '在同一系统用户和资料目录下，桌面图形界面、命令行与本机 MCP 共用账号、已保存的凭据、登录会话、邮箱绑定、业务缓存、日程、账号偏好和助手本机数据。命令登录默认保存会话。只有选择记住密码才保存学校密码，另行允许自动登录后才能用它自动重新登录。图形界面中未选择记住密码的登录只在当前窗口有效。旧版命令行独立目录的资料不会自动合并或删除。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '能以当前系统用户身份启动 MCP 服务的程序，可以使用已登录的账号调用命令行的全部读写操作。 例如，客户端可以查询成绩、财务记录、日程和邮件，也可以发信、提交预约或修改日程。UBAA 不按功能分配权限，学校业务写入不会另行弹窗。切号和批量清除本机数据须由客户端传入明确的确认参数。请只接入您信任的客户端，并检查其工具调用和数据发送设置。',
      bold: <(int, int)>[(0, 46)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '工具不会返回已保存的学校密码、邮箱专用密码或模型 API 密钥。您通过外部客户端输入的凭据和查询得到的资料可能被该客户端发送给其他服务。停止客户端或退出账号无法收回已交付的资料。',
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
      text:
          'UBAA 不提供独立账号注册。若桌面命令已切换账号或重新登录，旧窗口的清除操作可能中止。看到清除未完成的提示后，请重新核实当前登录和保留的数据。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通退出登录或清理缓存会保留自建日程、本机待办和账号偏好。切换账号须先验证新账号的身份，并取得图形界面的确认或命令调用中的明确确认参数。取消或认证失败不会更改原账号的数据和保存的密码。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '确认切换账号或选择“退出并清除本机数据”后，UBAA 会删除原账号在本机保存的密码、校园邮箱客户端专用密码、会话、学校缓存、模型服务配置、API 密钥、全部本机对话、个人记忆、自建日程、本机待办和账号偏好。学校服务器上的数据和北航云盘备份不受影响。',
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
    '桌面图形界面、命令行和 MCP 默认共用登录凭据、会话和本机数据。说明记住密码、自动登录、切换账号和清除数据的影响。',
    '说明本机 MCP 客户端可使用当前账号读取资料和办理业务，以及客户端对工具调用和数据发送的控制。',
  ],
);

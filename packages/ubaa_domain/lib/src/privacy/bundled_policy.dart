// 由 docs/site/tech/privacy-policy.md 生成。
import 'policy.dart';

const bundledPrivacyPolicy = PrivacyPolicyDocument(
  version: 23,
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
      text: '生效日期：2026 年 12 月 19 日。',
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
      text:
          '您可以在设置中按账号启用或关闭校园助手。关闭后，助手停止发起新任务和目标提醒，保留已有配置、授权和本机记录。重新启用时，请核对当前接收方和授权范围。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '保存模型服务即授权助手按需读取当前账号的校园资料，并将对话上下文和完成任务所需的信息发送给该服务。删除服务即撤销该授权。 新建服务或更换地址时，应用会显示服务地址和资料范围。点“同意并启用”才会保存。旧版配置保留连接参数和密钥，首次用于聊天前需补充确认一次。',
      bold: <(int, int)>[(0, 60)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '设备直接连接您选定的模型服务，按请求发送该服务的 API 密钥、模型名称和所需内容。 外部服务使用 HTTPS，本机服务可使用 HTTP。UBAA 的应用服务器不中转模型请求。学校登录凭据和同步密钥不提供给模型。请勿把密码、验证码、提取码或无关个人信息写入问题或资料中。',
      bold: <(int, int)>[(0, 42)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '点击“获取模型列表”会向所填地址请求可用模型。点击“测试连接”会发送示例问题和用于检测工具调用的算术工具说明，一次测试最多发起 3 次请求，可能产生费用。两项操作都会使用您为该服务提供的密钥，不发送对话、记忆或校园资料。保存的连接检测结果用于选择回答方式。',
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
          '从首页或业务页带入问题时，可在发送前查看、修改。在普通对话中，模型服务会收到您发送的问题原文和本次对话最近最多 10 轮问答的内容。 较长的历史可能只发送部分轮次或本机摘录。提问中写明的姓名、课程、文件名等也会随原文发送。工具按需使用当前北京时间。同一问题可能因工具调用和后续分析而多次发给该服务，每次请求都可能产生费用。',
      bold: <(int, int)>[(24, 66)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话的标题、问答和相关记录按账号以明文保存在本机 SQLite 数据库，由应用沙箱或系统文件权限保护，没有单独加密。 其中包括查询校园资料时的问答。设备随问答记录每轮模型调用次数。缩短发送给模型的上下文不会删除原问答。',
      bold: <(int, int)>[(0, 60)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '如不希望在本机保存问答，请在提问前选择临时对话。 临时对话仍会发送本次提问、本页上下文和所需资料，但只在本页内存中保留问答，离开后清空，不读写个人记忆。',
      bold: <(int, int)>[(0, 24)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话的执行回执卡片保存各项操作的序号、结果状态和记录时间。已有的历史卡片还可能包含资料类别、查询条件、名称、日期、时段、余量及供复查的事项标识和版本。删除对话会一并删除关联，不会删除事项。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '重新打开时，卡片显示的是当时的记录。复查原事项只更新当前页面的显示，不发送给模型，不重新办理。卡片摘要和事项关联不随续聊或助手同步发送。',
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
          '在同一账号下切换模型服务后继续提问，应用会将问题和上述范围内的历史问答直接发给当前已授权的服务，不再另行确认。 从助手加密同步导入的对话也适用此规则。若不希望新服务收到已有问答，请新建对话。服务配置和 API 密钥按账号保存在系统安全存储中。更换地址不沿用原密钥和授权。',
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
          '直接打开“校园资料与导航”时，设备在本机检索校历、校方公开资料摘要和应用说明。您在该页面填写的自备公开资料和检索词仅在本页使用，不保存、不发给模型。',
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
          '普通和临时对话均可按需向模型服务提供校园资料，包括财务收入、体测与健康信息、云盘和文件内容，无需按资料类别或轮次再次确认。 模型还可收到课程、考试和自建日程标题、日期、时段、地点、作业期限及正文、成绩、余额、书名、应还日、剩余续借次数、场地名称、可约情况、预约详情，以及资料来源、完整程度和临时引用。',
      bold: <(int, int)>[(0, 61)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '工具向模型提供脱敏结果，禁止发送学号、证件号等强身份标识，密码、Cookie、令牌、验证码等凭据，学校原始报文、本机路径或分享提取码。您主动写进提问的内容会随原文发送。聊天中的 Markdown 不加载外部图片，也不打开外部链接。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '安排复习等活动时，设备根据课表、考试、本机日程与待办和适用的场地预约计算空档。模型可根据空档和您的要求拟定或调整草稿。设备检查冲突，您确认后才写入日程。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '从通知导入日程时，模型服务会收到通知原文和当前北京时间，不附带聊天历史。您可在本机核对后决定是否添加。开启日程同步后，相关变更也会同步。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '查看课堂回放时，设备按需向学校获取课件。iOS 和 macOS 在本机识别所选 PPT 页的文字。其他平台如需使用支持图片的模型服务，须逐页查看图片、核对接收方并同意。该服务会收到这一页图片上的全部可见内容和识别要求。 不自动发送图片、完整课件、课件链接或账号。识别文字仅供当前课节在本机临时使用。',
      bold: <(int, int)>[(84, 109)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '课堂问答另行征得同意后，向所示服务发送本次问题、复习主题或自述的疑点、此面板最近最多 3 组问答，以及所选范围内最多 3 条相关引文。引文可包含逐字稿、章节、问答、摘要、PPT 识别文字、页码和可用时间。不附带图片、回放标识、播放地址、助手历史或个人记忆。不保存本轮问答。您可另行选择把自己的笔记或收藏保存到个人记忆。',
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
          '在聊天中委托学校业务时，原话和上下文按普通或临时对话的方式发送。 设备在本机核对操作对象和当前资格。模型服务可收到操作序号、工具名称、逐项办理状态和已核实的回执引用。应用可以根据回执中的实际预约时间或新应还日计算提醒时间。',
      bold: <(int, int)>[(0, 32)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话保存您发送的原话、模型回答和本机办理状态摘要。 问答可能包含课程名、书名、文件名等信息，可能在续聊时发给当前已授权的服务，也会在您使用助手加密同步时纳入快照。详细学校回执不写入聊天历史。临时对话只在本页内存中保留上下文。',
      bold: <(int, int)>[(0, 27)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '直接打开“文件办理”时，您在本机选择操作和对象，不请求模型。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '办理时填写的表单、照片、扫码结果、验证码和学校回执详情不作为工具结果发给模型。设备按业务需要将相应信息交给学校。下载课件、作业附件、本人提交的文件或云盘资料时，设备向对应学校服务请求文件。提交文件作业、上传北航云盘或云打印时，文件发给相应学校服务。应用不把这些文件、保存路径、分享链接或提取码作为办理结果发给模型。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '模型服务的只读授权不包括写入。 助手办理学校业务、创建或修改日程与待办、增删改个人记忆、导出日历、分享或删除云盘文件等操作，都需在本机核实对象并向您展示具体内容和后果，经您确认后才会执行。例如，续借会消耗一次续借机会。',
      bold: <(int, int)>[(0, 15)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '提交文件作业、永久删除云盘文件、取消分享、删除待打印任务或扫描件须本人确认。 批量评教、批量文件操作和添加多项复习日程时，您可以一次核对并确认清单，设备逐项检查。旧版办理授权不再生效。',
      bold: <(int, int)>[(0, 38)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '确认办理不能代替系统授权、现场扫码或本人验证。课堂问答和向模型发送单页课件图片仍分别征得您的同意。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通和临时对话中的操作都可能实际改变日程或学校记录。请以本机显示的执行回执和对应业务记录为准。模型回答或工具调用结束不表示提交成功。停止等待、离开临时对话或删除历史不会撤销已执行的操作。结果未知时请先核对，应用不会自动重复提交。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '个人记忆、建议和目标提醒',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '个人记忆默认关闭。 在“设置 → 模型服务 → 个人记忆”可启用并管理偏好、目标和学习经历，无须配置模型。类别、主题、来源、正文、目标进度和期限、课程、学期及收藏标记按账号在本机加密保存。开关、记录编号和更新时间不加密。在普通对话中保存或删除记忆前，应用会展示内容，请您确认。',
      bold: <(int, int)>[(0, 9)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '启用个人记忆后，普通对话可向模型服务提供匹配记录的类别、主题和正文，可能包含多条记录。 模型可据此参考您的偏好、学习目标和课堂收藏。管理页的搜索在本机进行。关闭后停止使用和保存记忆，已有记录仍可查看、删除或清空。清空记忆和清空对话互不影响。',
      bold: <(int, int)>[(0, 43)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '首页根据已加载的作业和日程变化在本机生成建议。目标跟进使用您保存的进度、期限和提醒选择，不在后台调用模型。每日提醒默认关闭。开启后，设备按账号保存提醒时间、随机通知标识和前台提醒日期。iOS 和 macOS 经系统许可后每天合并为一条本地通知，通知不显示目标正文。其他平台只在应用前台提醒。您可以在“目标跟进”关闭每日提醒。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '在个人记忆管理页编辑或删除单条记忆后，为便于撤销，页面会在内存中暂存修改前的内容。离开该页、保存下一次修改或清空记忆后，不能再撤销。撤销时，原内容按您主动保存的记忆处理。清空全部记忆不能撤销。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.heading,
      level: 3,
      text: '助手加密同步',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '助手加密同步默认关闭，与日程同步相互独立。 您在“设置 → 模型服务 → 助手加密同步”中同意启用后，设备会先直连当前账号的北航云盘，检查已有快照。手动同步时，设备把普通对话的标题和完整问答（可能包含模型对办理结果的描述）、已保存的个人记忆（包括目标跟进信息、学习经历的课程、学期和收藏标记，以及关闭记忆功能后保留的记录）、更新时间、版本和删除记录在本机加密，再上传到个人北航云盘。问答可能包含您输入或模型复述的校园信息。云盘可见文件大小、随机发布标识、序号和时间。不包含临时对话、草稿、卡片摘要、事项关联、工具原始返回、学校缓存、模型配置、授权或密钥。导入后仅在继续提问时向当前已授权的服务发送相关问答。同步不改变记忆开关。',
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
      kind: PrivacyPolicyBlockKind.heading,
      level: 2,
      text: '桌面命令与外部客户端',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '使用桌面命令单独授权 MCP 后，同一系统用户下可启动该命令的程序都能在许可范围内读取资料。客户端可收到个人安排的时段、缓存中的课程、考试或作业名称和地点，或指定校区的空教室查询结果。查询空教室会使用当前登录向学校发起请求。个人日程标题和学校凭据不提供给客户端。客户端可能再将结果发给其他服务。您可通过桌面命令撤销授权，但无法收回已提供的资料。',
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
          'UBAA 不提供独立账号注册。若桌面命令已切换账号或重新登录，旧窗口的清除操作可能中止。看到清除未完成的提示后，请重新核实当前登录和保留的数据。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通退出登录或清理缓存会保留自建日程、本机待办和账号偏好。使用其他账号登录时，UBAA 先验证新账号的身份，再请你确认是否清除原账号的本机数据。取消或认证失败不会更改原账号的数据和保存的密码。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '确认切换账号或选择“退出并清除本机数据”后，UBAA 会删除原账号在本机保存的密码、会话、学校缓存、模型服务配置、API 密钥、助手同步密钥、全部本机对话、个人记忆、自建日程、本机待办和账号偏好。学校服务器上的数据和北航云盘备份不受影响。',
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
  changes: <String>['确认切换账号或退出并清除本机数据时，也会删除原账号的自建日程和账号偏好。普通退出仍会保留这些数据。'],
);

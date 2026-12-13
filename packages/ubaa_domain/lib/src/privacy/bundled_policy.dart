// 由 docs/site/tech/privacy-policy.md 生成。
import 'policy.dart';

const bundledPrivacyPolicy = PrivacyPolicyDocument(
  version: 18,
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
      text: '生效日期：2026 年 12 月 13 日。',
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
          '从首页或业务页带入问题时，可在发送前查看、修改。在普通对话中，模型服务会收到您发送的问题原文和本次对话最近最多 10 轮问答的内容。 较长的历史可能只发送部分轮次或本机摘录。提问中写明的姓名、课程、文件名等也会随原文发送。工具按需使用当前北京时间。同一问题可能因工具调用和独立核实而多次发给该服务，每次请求都可能产生费用。',
      bold: <(int, int)>[(24, 66)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话的标题、问答和相关记录按账号以明文保存在本机 SQLite 数据库，由应用沙箱或系统文件权限保护，没有单独加密。 设备随问答记录每轮模型调用次数。缩短发送给模型的上下文不会删除原问答。临时对话发送本次提问和本页上下文，只在内存中保留，离开后清空，不读写个人记忆。',
      bold: <(int, int)>[(0, 60)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话还可保存查询和办理结果的卡片摘要，包括资料类别、获取时间、查询条件、名称、日期、时段、余量或结果状态。为复查已创建的日程或待办，设备可保留对应事项的本机标识和版本。删除对话会一并删除关联，不会删除事项。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '重新打开时，卡片显示的是当时的记录。点击刷新后，设备按当前账号、接收方和资料权限重新查询，按需向学校请求数据。刷新结果只在当前页面展示，不发送给模型，不重新办理。卡片摘要和事项关联不随续聊或助手同步发送。',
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
          '换用其他服务继续旧对话或首次使用导入的对话时，应用会显示接收方、主机和拟使用的历史范围，供您查看并确认。 拒绝时不发起请求、不改变授权、不删除记录。确认前内容发生变化须重新核对。同意后新服务取代原接收方，换回去也须再次确认。服务配置和 API 密钥按账号保存在系统安全存储中。更换地址须输入新密钥，原授权不沿用。',
      bold: <(int, int)>[(0, 52)],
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
          '在聊天中查询公开资料、查看设置、打开页面、修改偏好、清理学校查询缓存、播放课堂或导出日历时，问题和上下文按对话方式发送。设备可另将本轮原话发给当前模型服务，核实操作与条件。应用在本机查找资料或调用对应功能，只向模型返回处理状态，不把设置值、资料卡片、播放地址、日历文件或保存路径作为工具结果发送。',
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
          '普通和临时对话可查询校园资料。按类别授权后，模型服务可收到回答问题或办理所需的资料摘要。 课表与考试摘要包括名称、日期、时段和是否已安排。借阅摘要包括书名、应还日和剩余续借次数。场地摘要包括名称、时段、可约情况和限制。设备还可发送资料来源、完整程度和仅在本次任务有效的临时编号。',
      bold: <(int, int)>[(15, 44)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '查占用或空闲时段时，设备会结合课表、考试、本机日程与待办和适用的场地预约，向模型提供相关时段和资料完整程度，不附自建事项标题、备注或预约表单。您可以在“模型服务 → 资料与办理权限”逐项调整。在对话中选择“仅本次”只允许当前任务使用，选择“始终允许”会为该服务保存这项许可。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '通过本机资料卡查询成绩、余额等信息时，设备可单独发送本轮原话核实范围。自动查询向模型返回类别和状态，手选资料只返回状态。这类卡片的明细和本机筛选框的文字不作为工具结果发送，也不写入历史。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '使用原有的“校园查询”时，您可允许本轮查询，或沿用当前服务已有的校园查询摘要授权。模型服务可收到相关日期、时段、课程、考试或作业名称、地点、空教室和资料完整程度。旧版授权只适用于原有功能，不会自动开启新的资料类别。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '规划复习时，设备可以根据课表、考试和个人日程计算空档，向模型服务提供建议时段、冲突数量、相关考试时间和数据完整性。核实排期委托时，服务会单独收到本轮原话。',
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.bullet,
      level: 0,
      text:
          '在对话中核实日程操作时，服务会收到本轮原话、当前北京时间、上一轮成功办理的日程和待办各自的数量、是否有上条材料和待补充的事项信息。要求转换上一条通知时，还会发送那条通知原文。单独从通知导入时只发送通知原文和当前北京时间，须核对提取结果。普通对话会保存输入和日程回执，其中的标题、时间、重复规则和变更范围等可能随续聊发送。启用日程同步后，相关变更也会同步。',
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
          '课堂问答另行征得同意后，向所示服务发送本次问题、复习主题或自述的疑点，以及所选范围内最多 3 条相关引文。引文可包含逐字稿、章节、问答、摘要、PPT 识别文字、页码和可用时间。不附带图片、回放标识、播放地址、助手历史或个人记忆。不保存本轮问答。您可另行选择把自己的笔记或收藏保存到个人记忆。',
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
          '在聊天中委托学校业务时，原话和上下文仍按普通或临时对话的方式发送。 办理单项业务时，设备还可能单独将本轮原话发给当前模型服务，核实操作和限制条件。这次核实不附带历史、个人记忆、先前提议或学校返回的资料。引用上一轮某项结果时，应用在本机核对卡片中的对象和当前资格。批量办理也会按您指定的范围逐项检查。',
      bold: <(int, int)>[(0, 33)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '普通对话保存您发送的原话和简短的办理状态。 例如已完成、已拒绝、未全部成功、结果未知或已转交本机处理。详细学校回执不写入聊天历史。您写在问题里的课程名、书名、文件名等会随原话保存。原话和状态摘要可能在续聊时发给您同意的接收方，也会在您使用助手加密同步时纳入快照。临时对话只在本页内存中保留上下文。',
      bold: <(int, int)>[(0, 21)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '选择“单笔办理”时，只使用本次输入，不带聊天草稿或上下文。 办理消息和回执不写入聊天历史，也不参与助手同步。直接打开“文件办理”时，您在本机选择操作和对象，不请求模型。',
      bold: <(int, int)>[(0, 29)],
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
          '组合办理默认逐笔确认。 只有经过验证的模型配置才提供“自动续借单本图书”。您另行开启此选项、授权借阅资料并明确委托后，助手可在核实只有一本书符合条件时直接续借。续借会消耗一次续借机会。预约和后续创建日程或待办分别确认。您可以在“模型服务 → 资料与办理权限”关闭自动续借。',
      bold: <(int, int)>[(0, 11)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '旧版单笔办理授权仅在原有功能中生效。您明确委托后，助手可以直接执行部分操作，例如修改应用偏好。提交评教须逐门确认。提交文件作业、永久删除云盘文件、取消分享、删除待打印任务或扫描件也须本人确认。 批量文件操作先确认清单。关闭产品改进统计仍须确认。',
      bold: <(int, int)>[(47, 96)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text: '办理授权不代替系统授权、现场扫码或本人验证。更换历史接收方、发送校园资料、图片或记忆正文、保存推断记忆分别征得同意。',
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
          '个人记忆默认关闭。 在“设置 → 模型服务 → 个人记忆”可启用并管理偏好、目标和学习经历，无须配置模型。类别、主题、来源、正文、目标进度和期限、课程、学期及收藏标记按账号在本机加密保存。开关、记录编号和更新时间不加密。您在普通对话中明确要求记住的本人原话可直接保存，保存推断内容须逐次确认。通过聊天要求保存或删除记忆时，设备可另将本轮原话发给所选模型服务核实意图。删除需要明确具体主题。需要您辨认的候选记录只在本机显示。',
      bold: <(int, int)>[(0, 9)],
    ),
    PrivacyPolicyBlock(
      kind: PrivacyPolicyBlockKind.paragraph,
      level: 0,
      text:
          '启用后，普通对话可在本机自动匹配相关偏好、学习目标和薄弱点，用于规划或筛选。 模型可收到相应的规划建议，但不会自动收到记忆正文或列表。只有您为本轮接收方选定类别和主题，并在问题中提及该主题，服务才可收到最多 1 条匹配的最新正文。管理和搜索记忆在本机进行。关闭后停止使用和保存记忆，已有记录仍可查看、删除或清空。清空记忆和清空对话互不影响。',
      bold: <(int, int)>[(0, 38)],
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
          '助手加密同步默认关闭，与日程同步相互独立。 您在“设置 → 模型服务 → 助手加密同步”中同意启用后，设备会先直连当前账号的北航云盘，检查已有快照。手动同步时，设备把普通对话的标题和完整问答（包括日程回执和学校业务状态摘要）、已保存的个人记忆（包括目标跟进信息、学习经历的课程、学期和收藏标记，以及关闭记忆功能后保留的记录）、更新时间、版本和删除记录在本机加密，再上传到个人北航云盘。问答可能包含您输入或模型复述的校园信息。云盘可见文件大小、随机发布标识、序号和时间。不包含临时对话、草稿、卡片摘要、事项关联、工具原始返回、学校缓存、模型配置、授权或密钥。导入对话后，向模型发送前须重新确认接收方和历史范围。同步不改变记忆开关。',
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
          '“退出并清除本机数据”成功后会删除当前账号的本机凭据、会话、学校缓存、模型服务配置、API 密钥、助手同步密钥、全部本机对话和个人记忆，不删除北航云盘快照。本机日程与待办数据独立保存，退出或清缓存不会自动删除，如需删除请在日程设置中单独清除。已上报的服务端统计明细按上述保留期处理；如需删除或撤回，请通过上方联系方式联系维护者处理（此前已发起的删除请求会继续由应用重试至完成）。',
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
    '说明获取模型列表、测试连接和按类别发送校园资料的范围。',
    '说明普通对话保存的卡片摘要、事项关联和本机刷新方式。',
    '区分单本自动续借、旧版授权和仍需本人确认的操作。',
  ],
);

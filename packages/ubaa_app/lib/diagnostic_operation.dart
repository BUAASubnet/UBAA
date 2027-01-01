/// 本地排障阶段。记录的是程序操作，不接收用户输入或业务目标。
enum DiagnosticOperation {
  crash,
  initialization,
  login,
  reauthentication,
  accountScope,
  homeTodos('home_todos'),
  courseHub('course_hub'),
  libraryLoans('library_loans'),
  spocCourses('spoc'),
  spocFiles('spoc'),
  classroomCatalog('spoc'),
  classroomTranscript('spoc'),
  classroomSummary('spoc'),
  classroomSlides('spoc'),
  classroomPlayback('spoc'),
  bhpanCapabilities('bhpan'),
  bhpanWrite('bhpan'),
  spocDownload('spoc'),
  signinQr('signin'),
  signinScan('signin'),
  signinSave('signin'),
  bykcImage('bykc'),
  bykcImageSave('bykc'),
  cgyyLock('cgyy'),
  cgyyCaptcha('hangzhou_cgyy'),
  cgyyPurposes('cgyy'),
  routeChange,
  logout,
  read,
  writePrepare,
  writeCommit,
  assistant,
  appUpdate,
  readback,
  telemetry,
  cache('cache'),
  appService('app_service'),
  gradeWatch('grades'),
  cloudPrintDocuments('cloud_print'),
  cloudPrintPreview('cloud_print'),
  cloudPrintScan('cloud_print'),
  cloudPrintScanPdf('cloud_print'),
  cloudPrintUpload('cloud_print'),
  cloudPrintDelete('cloud_print'),
  cloudPrintStations('cloud_print'),
  cloudPrintRecords('cloud_print'),
  bhpanLogin('bhpan'),
  bhpanList('bhpan'),
  bhpanSize('bhpan'),
  bhpanSuggestName('bhpan'),
  bhpanShares('bhpan'),
  bhpanShareLink('bhpan'),
  bhpanDownloadPreparation('bhpan'),
  bhpanDownload('bhpan'),
  bhpanDelivery('bhpan'),
  ihomeList('ihome'),
  ihomeDetail('ihome'),
  ihomeConfig('ihome'),
  ihomeNotices('ihome'),
  ihomeNotice('ihome'),
  ihomeAgree('ihome'),
  ihomeReaction('ihome'),
  ihomeCreate('ihome'),
  ihomeWaitEvaluation('ihome'),
  ihomeEvaluate('ihome'),
  mailBind('mail'),
  mailFolders('mail'),
  mailList('mail'),
  mailDetail('mail'),
  mailAttachment('mail'),
  mailAction('mail'),
  mailSend('mail'),
  mailDraft('mail'),
  repairList('repair'),
  repairDetail('repair'),
  repairPhoto('repair'),
  repairCampuses('repair'),
  repairCommunities('repair'),
  repairBuildings('repair'),
  repairRequestForm('repair'),
  repairRepairForm('repair'),
  repairReview('repair'),
  repairCreate('repair'),
  repairReviewSubmit('repair'),
  healthCloudRead('health_cloud'),
  dormitoryRead('dormitory'),
  portalIdentity('portal'),
  portalMetrics('portal'),
  networkUsage('network'),
  financeRefresh('finance'),
  financeCache('finance'),
  agenda('agenda');

  const DiagnosticOperation([this.serviceFeature]);

  final String? serviceFeature;

  String get title => switch (this) {
    DiagnosticOperation.initialization => '应用启动',
    DiagnosticOperation.crash => '应用运行',
    DiagnosticOperation.appService => '应用服务',
    DiagnosticOperation.cache => '本机缓存',
    DiagnosticOperation.gradeWatch => '成绩更新',
    DiagnosticOperation.login => '登录',
    DiagnosticOperation.reauthentication => '重新验证',
    DiagnosticOperation.logout => '退出登录',
    DiagnosticOperation.routeChange => '网络连接',
    DiagnosticOperation.accountScope => '账号信息',
    DiagnosticOperation.courseHub => '课程汇总',
    DiagnosticOperation.homeTodos => '首页待办',
    DiagnosticOperation.portalIdentity => '个人资料',
    DiagnosticOperation.portalMetrics => '校园账户',
    DiagnosticOperation.networkUsage => '校园网流量',
    DiagnosticOperation.financeRefresh => '财务',
    DiagnosticOperation.financeCache => '财务缓存',
    DiagnosticOperation.dormitoryRead => '宿舍查询',
    DiagnosticOperation.healthCloudRead => '健康云',
    DiagnosticOperation.agenda => '日程',
    DiagnosticOperation.libraryLoans => '图书借阅',
    DiagnosticOperation.readback => '核对状态',
    DiagnosticOperation.bhpanCapabilities ||
    DiagnosticOperation.bhpanDelivery ||
    DiagnosticOperation.bhpanDownload ||
    DiagnosticOperation.bhpanDownloadPreparation ||
    DiagnosticOperation.bhpanList ||
    DiagnosticOperation.bhpanLogin ||
    DiagnosticOperation.bhpanShareLink ||
    DiagnosticOperation.bhpanShares ||
    DiagnosticOperation.bhpanSize ||
    DiagnosticOperation.bhpanSuggestName ||
    DiagnosticOperation.bhpanWrite => '北航云盘',
    DiagnosticOperation.ihomeConfig ||
    DiagnosticOperation.ihomeDetail ||
    DiagnosticOperation.ihomeList ||
    DiagnosticOperation.ihomeNotice ||
    DiagnosticOperation.ihomeNotices ||
    DiagnosticOperation.ihomeAgree ||
    DiagnosticOperation.ihomeReaction ||
    DiagnosticOperation.ihomeCreate ||
    DiagnosticOperation.ihomeWaitEvaluation ||
    DiagnosticOperation.ihomeEvaluate => 'iHome',
    DiagnosticOperation.mailAction ||
    DiagnosticOperation.mailAttachment ||
    DiagnosticOperation.mailBind ||
    DiagnosticOperation.mailDetail ||
    DiagnosticOperation.mailDraft ||
    DiagnosticOperation.mailFolders ||
    DiagnosticOperation.mailList ||
    DiagnosticOperation.mailSend => '校园邮箱',
    DiagnosticOperation.repairBuildings ||
    DiagnosticOperation.repairCampuses ||
    DiagnosticOperation.repairCommunities ||
    DiagnosticOperation.repairCreate ||
    DiagnosticOperation.repairDetail ||
    DiagnosticOperation.repairList ||
    DiagnosticOperation.repairPhoto ||
    DiagnosticOperation.repairRepairForm ||
    DiagnosticOperation.repairRequestForm ||
    DiagnosticOperation.repairReview ||
    DiagnosticOperation.repairReviewSubmit => '随手拍',
    DiagnosticOperation.cloudPrintDocuments ||
    DiagnosticOperation.cloudPrintDelete ||
    DiagnosticOperation.cloudPrintPreview ||
    DiagnosticOperation.cloudPrintRecords ||
    DiagnosticOperation.cloudPrintScan ||
    DiagnosticOperation.cloudPrintScanPdf ||
    DiagnosticOperation.cloudPrintStations ||
    DiagnosticOperation.cloudPrintUpload => '云打印',
    DiagnosticOperation.signinQr ||
    DiagnosticOperation.signinScan ||
    DiagnosticOperation.signinSave => '扫码签到',
    DiagnosticOperation.bykcImage ||
    DiagnosticOperation.bykcImageSave => '博雅课程',
    DiagnosticOperation.cgyyCaptcha ||
    DiagnosticOperation.cgyyLock ||
    DiagnosticOperation.cgyyPurposes => '空间预约',
    DiagnosticOperation.classroomCatalog ||
    DiagnosticOperation.classroomPlayback ||
    DiagnosticOperation.classroomSlides ||
    DiagnosticOperation.classroomSummary ||
    DiagnosticOperation.classroomTranscript => 'SPOC 课堂',
    DiagnosticOperation.spocFiles ||
    DiagnosticOperation.spocCourses ||
    DiagnosticOperation.spocDownload => 'SPOC 文件',
    DiagnosticOperation.writeCommit ||
    DiagnosticOperation.writePrepare => '提交操作',
    DiagnosticOperation.read => '读取数据',
    DiagnosticOperation.assistant => '校园助手',
    DiagnosticOperation.appUpdate => '应用更新',
    DiagnosticOperation.telemetry => '应用服务',
  };

  static Iterable<String> get serviceFeatures =>
      values.map((operation) => operation.serviceFeature).whereType<String>();
}

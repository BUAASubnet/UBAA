/// 校方报道只描述发布时的情况，不能代替本学期通知、个人资格或实时业务数据。
typedef CampusGuideSource = ({
  String topic,
  String date,
  String scope,
  String url,
});
const _shahe = (
  topic: '沙河校区图书馆开馆一周年',
  date: '2026-10-23',
  scope: '沙河校区图书馆',
  url: 'https://news.buaa.edu.cn/info/1004/70089.htm',
);
const _xueyuan = (
  topic: '2025 年度候选新闻中的馆舍改造介绍',
  date: '2025-12-26',
  scope: '学院路校区图书馆',
  url: 'https://news.buaa.edu.cn/info/1002/67842.htm',
);

String campusGuideLabel(int number, CampusGuideSource source) =>
    '[$number] ${source == _shahe || source == _xueyuan ? source.scope : source.topic}';

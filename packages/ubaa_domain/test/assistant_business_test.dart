import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

typedef F = AiBusinessField;

void main() {
  test('排除按实际值匹配，覆盖检查也接受名称中的排除词', () {
    const criteria = AiBusinessCriteria(
      fields: [F.batchAll],
      terms: ['全部'],
      exclude: ['体育'],
      batchRequest: '全部评教，别评体育课',
    );
    const sports = {F.name: '体育课'};
    expect(criteria.coversBatchNames(sports), isTrue);
    expect(criteria.matches(sports, batch: true), isFalse);
    expect(criteria.batchTargets(['体育课', '高数'], (e) => {F.name: e}), ['高数']);
    expect(
      criteria.batchTargets(['体育课', '高数', '高数'], (e) => {F.name: e}),
      isEmpty,
    );
  });
  test('全体筛选不能吞掉未绑定的名称或未匹配的排除限制', () {
    for (final criteria in [
      const AiBusinessCriteria(
        fields: [F.batchAll],
        terms: ['全部'],
        batchRequest: '高数的全部评教',
      ),
      const AiBusinessCriteria(
        fields: [F.batchAll],
        terms: ['全部'],
        exclude: ['除了高数'],
        batchRequest: '除了高数，全部评教',
      ),
      const AiBusinessCriteria(
        fields: [F.batchAll],
        terms: ['全部'],
        exclude: ['体育课'],
        batchRequest: '别评体育课，全部评教',
      ),
      const AiBusinessCriteria(
        fields: [F.batchAll],
        terms: ['一门'],
        batchRequest: '请评教一门',
      ),
    ]) {
      expect(criteria.batchTargets(['高数', '英语'], (e) => {F.name: e}), isEmpty);
    }
  });
  test('作业标题或文件名按原序唯一命中，冲突、重复、漏项整批停止', () {
    const criteria = AiBusinessCriteria(
      fields: [F.batchName, F.batchName],
      terms: ['实验乙', '实验甲'],
    );
    AiBusinessFacts facts((String, String) row) => {
      F.assignment: row.$1,
      F.name: row.$2,
    };
    const a = ('实验甲', '题目甲'), b = ('实验乙', '题目乙');
    expect(criteria.batchTargets([a, b], facts), [b, a]);
    for (final rows in [
      [a],
      [a, b, ('其他', '实验甲')],
      [a, b, ('实验乙', '题目丙')],
      [a, ('另一份作业', '实验乙')],
      [('实验乙', '实验甲')],
    ]) {
      expect(criteria.batchTargets(rows, facts), isEmpty);
    }
    const all = AiBusinessCriteria(fields: [F.batchAll], terms: ['全部']);
    expect(all.batchTargets([a, ('实验甲', '题目乙')], facts), isEmpty);
    const single = AiBusinessCriteria(fields: [F.assignment], terms: ['实验乙']);
    expect(single.batchTargets([a, b], facts), isEmpty);
  });
}

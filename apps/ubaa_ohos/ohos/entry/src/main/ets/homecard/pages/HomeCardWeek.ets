import { WeekCell, WeekRow, WeekView } from '../HomeCardModel';
import { CardPalette, openCard, switchWeek } from '../HomeCardTheme';

let storage = new LocalStorage();

const weekdays: Array<string> = ['一', '二', '三', '四', '五', '六', '日'];

@Entry(storage)
@Component
struct HomeCardWeek {
  @LocalStorageProp('week') week: WeekView = new WeekView();
  @LocalStorageProp('bundleName') bundleName: string = 'cn.edu.ubaa';

  private palette(): CardPalette {
    return new CardPalette();
  }

  private today(weekday: number): boolean {
    return this.week.current && weekday === this.week.todayWeekday;
  }

  private rowHeight(row: WeekRow): number {
    let count = 1;
    for (let index = 0; index < row.cells.length; index++) {
      count = Math.max(count, row.cells[index].entries.length);
    }
    return count * 72;
  }

  @Builder
  course(item: WeekCell) {
    Column() {
      if (item.title.length > 0 && item.isFirst) {
        Text(item.title)
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (item.time.length > 0) {
          Text(`至 ${item.time}`)
            .fontSize(7.5)
            .fontColor('#F0F4FF')
            .maxLines(1)
            .margin({ top: 1 })
        }
        if (item.place.length > 0) {
          Text(`@${item.place}`)
            .fontSize(7.5)
            .fontColor('#E6ECFF')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
    }
    .layoutWeight(1)
    .width('100%')
    .padding({ left: 2, right: 2, top: 0, bottom: 0 })
    .margin({ left: 1, right: 1 })
    .borderRadius({ topLeft: item.isFirst ? 5 : 0, topRight: item.isFirst ? 5 : 0,
      bottomLeft: item.isLast ? 5 : 0, bottomRight: item.isLast ? 5 : 0 })
    .backgroundColor(this.palette().course(item.color))
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Start)
  }

  @Builder
  cell(item: WeekCell, weekday: number) {
    Column({ space: 2 }) {
      ForEach(item.entries, (entry: WeekCell) => {
        this.course(entry)
      }, (entry: WeekCell, index: number) => `${index}:${entry.title}:${entry.time}:${entry.place}`)
    }
    .layoutWeight(1)
    .height('100%')
    .margin({ left: 1, right: 1 })
    .backgroundColor(this.today(weekday) ? this.palette().accentSoft : '#00000000')
  }

  @Builder
  footer() {
    Row({ space: 2 }) {
      Button('‹')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.week.canGoBack ? this.palette().accent : this.palette().muted)
        .backgroundColor('#00000000')
        .width(42)
        .height(20)
        .padding(0)
        .enabled(this.week.canGoBack)
        .onClick(() => switchWeek(this, -1))
      Button('本周')
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.week.canGoBack || this.week.canGoForward
          ? this.palette().accent
          : this.palette().muted)
        .backgroundColor('#00000000')
        .width(54)
        .height(20)
        .padding(0)
        .onClick(() => switchWeek(this, 0))
      Button('›')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.week.canGoForward ? this.palette().accent : this.palette().muted)
        .backgroundColor('#00000000')
        .width(42)
        .height(20)
        .padding(0)
        .enabled(this.week.canGoForward)
        .onClick(() => switchWeek(this, 1))
    }
    .width('100%')
    .height(22)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  header() {
    Row() {
      Text('')
        .width(44)
      ForEach(
        this.week.dates,
        (date: string, index: number) => {
          Column() {
            Text(weekdays[index])
              .fontSize(8)
              .fontColor(this.today(index + 1) ? this.palette().accent : this.palette().secondary)
            Text(date)
              .fontSize(10)
              .fontWeight(this.today(index + 1) ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.today(index + 1) ? this.palette().accent : this.palette().ink)
              .margin({ top: 1 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Center)
        },
        (date: string, index: number) => `${this.week.index}:${index}:${date}`,
      )
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ bottom: 3 })
  }

  build() {
    Column({ space: 2 }) {
      Row() {
        Text(this.week.label)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().accent)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: 2, bottom: 2 })

      this.header()

      if (!this.week.hasRows) {
        Text(this.week.message)
          .fontSize(11)
          .fontColor(this.palette().secondary)
          .margin({ top: 12 })
          .layoutWeight(1)
      } else {
        if (!this.week.hasCourses) {
          Text('本周没有已安排课程')
            .fontSize(9)
            .fontColor(this.palette().secondary)
            .height(14)
        }
        List() {
          ForEach(
            this.week.rows,
            (row: WeekRow) => {
              ListItem() {
                Row() {
                  Column({ space: 1 }) {
                    if (row.section > 0) {
                      Text(`${row.section}`)
                        .fontSize(10)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(this.palette().ink)
                    }
                    Text(row.time).fontSize(8).fontColor(this.palette().secondary)
                    Text(row.endTime).fontSize(8).fontColor(this.palette().secondary)
                  }
                  .width(44)
                  .height('100%')
                  .justifyContent(FlexAlign.Center)
                  .alignItems(HorizontalAlign.Center)
                  ForEach(
                    row.cells,
                    (item: WeekCell, index: number) => {
                      this.cell(item, index + 1)
                    },
                    (item: WeekCell, index: number) => `${this.week.index}:${row.time}:${index}:${item.title}:${item.time}`,
                  )
                }
                .width('100%')
                .height(this.rowHeight(row))
                .alignItems(VerticalAlign.Center)
              }
            },
            (row: WeekRow, index: number) => `${this.week.index}:${index}:${row.time}`,
          )
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }

      if (this.week.weekCount > 0) {
        this.footer()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette().surface)
    .padding({ left: 8, right: 8, top: 8, bottom: 6 })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openCard(this, this.bundleName, ''))
  }
}

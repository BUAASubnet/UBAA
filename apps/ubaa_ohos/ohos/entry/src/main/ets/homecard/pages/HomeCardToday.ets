import { HomeCardRow, TodayView } from '../HomeCardModel';
import { CardPalette, openCard } from '../HomeCardTheme';

let storage = new LocalStorage();

@Entry(storage)
@Component
struct HomeCardToday {
  @LocalStorageProp('today') today: TodayView = new TodayView();
  @LocalStorageProp('bundleName') bundleName: string = 'cn.edu.ubaa';

  private palette(): CardPalette {
    return new CardPalette();
  }

  @Builder
  row(item: HomeCardRow) {
    Row({ space: 8 }) {
      Column({ space: 1 }) {
        Text(item.timeText.length > 0 ? item.timeText : '待定')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().ink)
          .maxLines(1)
        if (item.ongoing) {
          Text('进行中')
            .fontSize(9)
            .fontColor(this.palette().accent)
        } else if (item.endText.length > 0) {
          Text(`至 ${item.endText}`)
            .fontSize(9)
            .fontColor(this.palette().muted)
            .maxLines(1)
        }
      }
      .width(46)
      .alignItems(HorizontalAlign.End)
      Column({ space: 1 }) {
        Row({ space: 4 }) {
          if (item.tag.length > 0) {
            Text(item.tag)
              .fontSize(10)
              .fontColor(this.palette().accent)
              .backgroundColor(this.palette().accentSoft)
              .borderRadius(6)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .maxLines(1)
          }
          Text(item.title)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().ink)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        if (item.place.length > 0) {
          Text(item.place)
            .fontSize(10)
            .fontColor(this.palette().secondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 4, bottom: 4 })
    .backgroundColor(item.ongoing ? this.palette().accentSoft : '#00000000')
    .borderRadius(8)
    .onClick(() => openCard(this, this.bundleName, item.link.length > 0 ? item.link : this.today.cardLink))
  }

  build() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(this.today.hasDayLabel ? this.today.dayLabel : '今天')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().accent)
        Blank()
        if (this.today.rows.length > 0) {
          Text(`${this.today.total > 0 ? this.today.total : this.today.rows.length} 项`)
            .fontSize(9)
            .fontColor(this.palette().accent)
            .backgroundColor(this.palette().accentSoft)
            .borderRadius(7)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
      }
      .width('100%')

      if (this.today.rows.length === 0) {
        Text(this.today.message)
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .margin({ top: 8 })
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.today.updateHint.length > 0) {
          Text(this.today.updateHint)
            .fontSize(11)
            .fontColor(this.palette().secondary)
        }
      } else {
        List({ space: 2 }) {
          ForEach(
            this.today.rows,
            (item: HomeCardRow) => {
              ListItem() {
                this.row(item)
              }
            },
            (item: HomeCardRow, index: number) => `${index}:${item.title}:${item.timeText}`,
          )
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }

      if (this.today.hasMore || this.today.hasDue) {
        Row({ space: 6 }) {
          if (this.today.hasMore) {
            Text(this.today.moreText)
              .fontSize(9)
              .fontColor(this.palette().secondary)
          }
          if (this.today.hasDue) {
            Text(this.today.dueLine)
              .fontSize(9)
              .fontColor(this.palette().orange)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette().surface)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openCard(this, this.bundleName, this.today.cardLink))
  }
}

import { UpNextView } from '../HomeCardModel';
import { CardPalette, openCard } from '../HomeCardTheme';

let storage = new LocalStorage();

@Entry(storage)
@Component
struct HomeCardUpNext {
  @LocalStorageProp('upNext') upNext: UpNextView = new UpNextView();
  @LocalStorageProp('bundleName') bundleName: string = 'cn.edu.ubaa';

  private palette(): CardPalette {
    return new CardPalette();
  }

  private target(): string {
    return this.upNext.hasPrimary && this.upNext.primary.link.length > 0
      ? this.upNext.primary.link
      : this.upNext.cardLink;
  }

  build() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text('接下来')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().accent)
        Blank()
        if (this.upNext.hasPrimary && this.upNext.primary.ongoing) {
          Text('进行中')
            .fontSize(9)
            .fontColor(this.palette().accent)
            .backgroundColor(this.palette().accentSoft)
            .borderRadius(7)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
      }
      .width('100%')

      if (!this.upNext.hasPrimary) {
        Text(this.upNext.message)
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .margin({ top: 6 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.upNext.updateHint.length > 0) {
          Text(this.upNext.updateHint)
            .fontSize(11)
            .fontColor(this.palette().secondary)
        }
      } else {
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Text(this.upNext.primary.timeText)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.palette().accent)
              .maxLines(1)
            if (this.upNext.primary.place.length > 0) {
              Text(this.upNext.primary.place)
                .fontSize(10)
                .fontColor(this.palette().secondary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
          }
          .width('100%')

          Row({ space: 4 }) {
            if (this.upNext.primary.tag.length > 0) {
              Text(this.upNext.primary.tag)
                .fontSize(10)
                .fontColor(this.palette().accent)
                .backgroundColor(this.palette().accentSoft)
                .borderRadius(6)
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                .maxLines(1)
            }
            Text(this.upNext.primary.title)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.palette().ink)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          if (this.upNext.extraCount > 0) {
            Text(`+${this.upNext.extraCount}`)
              .fontSize(10)
              .fontColor(this.palette().muted)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .onClick(() => openCard(this, this.bundleName, this.target()))
      }
      if (this.upNext.hasSecondary) {
        Blank()
        Text(this.upNext.secondary.text)
          .fontSize(11)
          .fontColor(this.upNext.secondary.kind === 'exam'
            ? this.palette().accent : this.palette().secondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .onClick(() => openCard(this, this.bundleName,
            this.upNext.secondary.link.length > 0 ? this.upNext.secondary.link : this.upNext.cardLink))
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette().surface)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openCard(this, this.bundleName, this.upNext.cardLink))
  }
}

import { HomeCardRow, TodoView } from '../HomeCardModel';
import { CardPalette, openCard } from '../HomeCardTheme';

let storage = new LocalStorage();

@Entry(storage)
@Component
struct HomeCardTodo {
  @LocalStorageProp('todo') todo: TodoView = new TodoView();
  @LocalStorageProp('bundleName') bundleName: string = 'cn.edu.ubaa';

  private palette(): CardPalette {
    return new CardPalette();
  }

  @Builder
  row(item: HomeCardRow) {
    Row({ space: 8 }) {
      Column()
        .width(3)
        .height(26)
        .backgroundColor(this.palette().kindColor(item.kind))
        .borderRadius(2)
      Column({ space: 1 }) {
        Text(item.title)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().ink)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.place.length > 0 ? `${item.timeText} · ${item.place}` : item.timeText)
          .fontSize(9)
          .fontColor(item.ongoing ? this.palette().orange : this.palette().secondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 4, bottom: 4 })
    .onClick(() => openCard(this, this.bundleName, item.link.length > 0 ? item.link : this.todo.cardLink))
  }

  build() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text('待办')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().accent)
        Blank()
        if (this.todo.hasFooter) {
          Text(this.todo.footer)
            .fontSize(9)
            .fontColor(this.palette().muted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')

      if (this.todo.rows.length === 0) {
        Text(this.todo.message)
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .margin({ top: 8 })
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.todo.updateHint.length > 0) {
          Text(this.todo.updateHint)
            .fontSize(11)
            .fontColor(this.palette().secondary)
        }
      } else {
        List({ space: 2 }) {
          ForEach(
            this.todo.rows,
            (item: HomeCardRow) => {
              ListItem() {
                this.row(item)
              }
            },
            (item: HomeCardRow, index: number) => `${index}:${item.kind}:${item.title}`,
          )
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette().surface)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => openCard(this, this.bundleName, this.todo.cardLink))
  }
}

import { GatewayPath, LinkKind, NodeStatus } from '../../core/model/Models';
import { MessageKeys } from '../../core/model/MessageKeys';
import { model, NodeRow } from '../AppModel';
import { StagedSetup } from '../../core/pairing/StagedSetup';
import { Strings } from '../i18n/Strings';
import { Metrics, TypeScale, withAlpha, tileAlpha } from '../theme/Tokens';
import { BusyLine, EmptyState, Header, StateBadge, nodeTone, palette } from './Components';

@ComponentV2
export struct HomeScreen {
  build() {
    Column() {
      Header({
        title: Strings.text(MessageKeys.APP_NAME),
        dark: model.dark,
        actionIcon: $r('sys.symbol.gearshape'),
        actionIcon2: $r('sys.symbol.plus'),
        actionIcon3: $r('sys.symbol.arrow_clockwise'),
        onAction: () => {
          model.pushSettings();
        },
        onAction2: () => {
          model.beginPairing();
          model.pushAddNode();
        },
        onAction3: () => {
          model.refreshNodes();
        }
      })
      ForEach(model.pendingSetups, (pending: StagedSetup) => {
        Row({ space: Metrics.gapS }) {
          StateBadge({
            label: Strings.text(MessageKeys.NODE_PENDING),
            color: palette(model.dark).warn,
            dark: model.dark
          })
          Text(pending.nodeName)
            .fontSize(TypeScale.body)
            .fontColor(palette(model.dark).textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Button(Strings.text(MessageKeys.ACTION_RETRY))
            .enabled(!model.checkingApprovals.includes(pending.origin))
            .fontSize(TypeScale.caption)
            .fontColor(palette(model.dark).accentOnBg)
            .backgroundColor(palette(model.dark).accent)
            .borderRadius(Metrics.radiusControl)
            .height(Metrics.rowSettings)
            .padding({ left: Metrics.gapM, right: Metrics.gapM })
            .onClick(() => {
              model.retryStaged(pending.origin);
            })
          Button(Strings.text(MessageKeys.ACTION_CANCEL))
            .fontSize(TypeScale.caption)
            .fontColor(palette(model.dark).textSecondary)
            .backgroundColor(palette(model.dark).bgElevated)
            .height(Metrics.rowSettings)
            .onClick(() => { model.abandonPending(pending.origin); })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin, top: Metrics.gapS, bottom: Metrics.gapS })
      }, (pending: StagedSetup) => `${pending.origin}|${pending.certificateFingerprint}`)
      Refresh({ refreshing: model.refreshing }) {
        if (model.nodes.length === 0) {
          Scroll() {
            EmptyState({
              title: Strings.text(MessageKeys.EMPTY_TITLE),
              body: Strings.text(MessageKeys.EMPTY_BODY),
              actionLabel: Strings.text(MessageKeys.ACTION_ADD_NODE),
              dark: model.dark,
              onAction: () => {
                model.beginPairing();
                model.pushAddNode();
              }
            })
            .height('100%')
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
        } else {
          List() {
            ForEach(model.nodes, (row: NodeRow) => {
              ListItem() {
                this.NodeRowView(row)
              }
              .padding({ left: Metrics.gapM, right: Metrics.gapM })
            }, (row: NodeRow) =>
              // ArkUI reuses a row while its key is unchanged, including values passed by copy.
              `${row.node.id}|${row.status}|${row.chosen === null ? '' : row.chosen.origin}`)
          }
          .width('100%')
          .scrollBar(BarState.Off)
        }
      }
      .layoutWeight(1)
      .width('100%')
      .onRefreshing(() => {
        model.refreshNodes();
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(palette(model.dark).bg)
  }

  @Builder
  LinkDotsView(row: NodeRow) {
    Row({ space: Metrics.gapM }) {
      ForEach([LinkKind.Local, LinkKind.Tunnel], (kind: LinkKind) => {
        if (row.node.paths.some((path: GatewayPath) => path.link === kind)) {
          Row({ space: 4 }) {
            Circle()
              .width(7)
              .height(7)
              .fill(row.linkTone(kind, model.dark))
            Text(Strings.text(kind === LinkKind.Local ? MessageKeys.NODE_LAN : MessageKeys.NODE_TUNNEL))
              .fontSize(TypeScale.caption)
              .fontColor(row.linkTone(kind, model.dark))
              .maxLines(1)
          }
        }
      }, (kind: LinkKind) => `${kind}`)
    }
  }

  @Builder
  NodeRowView(row: NodeRow) {
    Row({ space: Metrics.gapM }) {
      Text(row.node.name)
        .fontSize(TypeScale.headline)
        .fontWeight(FontWeight.Medium)
        .fontColor(row.status === NodeStatus.Offline
          ? palette(model.dark).textTertiary : palette(model.dark).textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (row.status === NodeStatus.PendingApproval || row.status === NodeStatus.Unknown) {
        StateBadge({
          label: Strings.text(MessageKeys.forNodeStatus(row.status)),
          color: nodeTone(row.status, model.dark),
          dark: model.dark
        })
      } else {
        this.LinkDotsView(row)
      }
    }
    .width('100%')
    .height(Metrics.rowNode)
    .padding({ left: Metrics.gapM, right: Metrics.gapM })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(model.catalogNodeId === row.node.id
      ? withAlpha(palette(model.dark).accent, tileAlpha(model.dark))
      : palette(model.dark).bgElevated)
    .borderRadius(Metrics.radiusCard)
    .border({ width: 1, color: palette(model.dark).hairline })
    .margin({
      top: Metrics.gapS / 2,
      bottom: Metrics.gapS / 2
    })
    .onClick(() => {
      model.selectNode(row.node.id);
    })
  }
}

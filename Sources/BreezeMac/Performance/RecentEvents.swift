import SwiftUI
import BreezeCore

struct RecentEvents: View {
    @ObservedObject var monitor: SystemMonitor
    @State private var expanded = false
    var body: some View {
        let events = monitor.history.events
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("仅回看 BreezeMac 运行期间最近 10 分钟内观察到的异常，不保留应用或网页名称。")
                    .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                ForEach(events.reversed()) { event in
                    Divider()
                    HStack {
                        Text(event.start.formatted(date: .omitted, time: .standard))
                        if event.last != event.start {
                            Text("–")
                            Text(event.last.formatted(date: .omitted, time: .standard))
                        }
                        Spacer()
                        Text(event.reason.rawValue).foregroundStyle(Color.ink)
                        if let peak = event.peakCPU {
                            Text("CPU 峰值 " + Units.percent(peak)).frame(width: 125, alignment: .trailing)
                        }
                    }.font(.callout).monospacedDigit().foregroundStyle(Color.subtle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
        } label: {
            HStack {
                Label("近 10 分钟", systemImage: "clock.arrow.circlepath").font(.system(size: 13, weight: .semibold))
                Spacer()
                if let event = events.last {
                    Text("\(events.count) 段异常 · 最近 " + event.last.formatted(date: .omitted, time: .standard)
                         + " " + event.reason.rawValue).foregroundStyle(Color.coral)
                } else {
                    Text("该时段暂未记录到高负载").foregroundStyle(Color.subtle)
                }
            }.font(.callout)
        }.panelStyle(padding: 13)
    }
}

import SwiftUI
import BreezeCore

struct RecentEvents: View {
    @ObservedObject var monitor: SystemMonitor
    @State private var expanded = false

    var body: some View {
        let events = monitor.history.events
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("仅记录 BreezeMac 运行期间近 10 分钟的系统负载，不保留应用或网页名称。")
                    .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                ForEach(events.reversed()) { event in
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: symbol(event.reason))
                            .font(.system(size: 14)).foregroundStyle(Color.coral).frame(width: 18)
                        Text(event.reason.rawValue).foregroundStyle(Color.ink)
                        Spacer()
                        Text(event.start.formatted(date: .omitted, time: .standard))
                        if event.last != event.start {
                            Text("–")
                            Text(event.last.formatted(date: .omitted, time: .standard))
                        }
                        Text(event.peakCPU.map { "CPU 峰值 " + Units.percent($0) } ?? "—")
                            .frame(width: 125, alignment: .trailing)
                    }.font(.callout).monospacedDigit().foregroundStyle(Color.subtle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.subtle)
                Text("近 10 分钟").fontWeight(.medium)
                Spacer()
                if let event = events.last {
                    Text("\(events.count) 段异常 · 最近 " + event.last.formatted(date: .omitted, time: .standard)
                         + " " + event.reason.rawValue).foregroundStyle(Color.coral)
                } else {
                    Text("暂未记录到高负载").foregroundStyle(Color.subtle)
                }
            }.font(.system(size: 13))
        }
        .padding(.vertical, 13).padding(.horizontal, 20)
    }

    private func symbol(_ reason: LoadHistory.Reason) -> String {
        switch reason {
        case .heat: "thermometer.high"
        case .cpu: "cpu"
        case .pressure: "memorychip"
        case .swap: "arrow.left.arrow.right"
        }
    }
}

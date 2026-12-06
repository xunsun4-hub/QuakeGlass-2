import Foundation
import MapKit
import Observation

/// 用户选定的一个地点。
struct PickedPlace: Equatable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double
    /// 关于这个位置的补充说明，例如“以所属县（区）中心代替”。
    let note: String?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// 联网地点搜索（Apple 地图）。内置地名库只到乡镇、街道一级的名称，
/// 更细的地点（社区、村、小区、道路、具体场所）通过这里查找。
/// 在中国大陆，Apple 地图的地点数据由高德提供。
@Observable
final class OnlinePlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
    struct Suggestion: Identifiable {
        let id: Int
        let title: String
        let subtitle: String
        let completion: MKLocalSearchCompletion
    }

    private(set) var suggestions: [Suggestion] = []
    /// 联网搜索不可用时的说明。
    private(set) var statusText: String?
    private(set) var isSearching = false

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        // 让结果优先落在中国及周边；并不排除其他地区。
        completer.region = MapDefaults.chinaRegion
    }

    /// 输入变化时调用。系统会自己等输入稳定后再发起查询。
    func update(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            completer.cancel()
            suggestions = []
            statusText = nil
            isSearching = false
            return
        }
        isSearching = true
        statusText = nil
        completer.queryFragment = trimmed
    }

    // MARK: MKLocalSearchCompleterDelegate

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        DispatchQueue.main.async {
            var items: [Suggestion] = []
            for (index, completion) in results.prefix(25).enumerated() {
                items.append(
                    Suggestion(id: index, title: completion.title, subtitle: completion.subtitle, completion: completion)
                )
            }
            self.suggestions = items
            self.isSearching = false
            self.statusText = items.isEmpty ? "联网没有找到匹配的地点" : nil
        }
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.suggestions = []
            self.isSearching = false
            self.statusText = "联网搜索暂时不可用，请检查网络"
        }
    }

    // MARK: 解析坐标

    /// 把一条联网搜索建议解析成带坐标的地点。
    func resolve(_ suggestion: Suggestion) async -> PickedPlace? {
        let request = MKLocalSearch.Request(completion: suggestion.completion)
        guard let response = try? await MKLocalSearch(request: request).start(),
              let item = response.mapItems.first
        else { return nil }
        let coordinate = item.location.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        let name = suggestion.subtitle.isEmpty ? suggestion.title : "\(suggestion.title)（\(suggestion.subtitle)）"
        return PickedPlace(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, note: nil)
    }

    /// 把内置地名库里的一条地名解析成带坐标的地点。
    /// 有自己坐标的直接使用；乡镇、街道等没有坐标的，先联网按全称查找，查不到再用上级行政区的中心点代替。
    static func resolve(_ place: Place) async -> PickedPlace? {
        if let own = place.ownCoordinate {
            return PickedPlace(name: place.path, latitude: own.latitude, longitude: own.longitude, note: nil)
        }

        let fallback = place.fallbackCoordinate
        if let found = await geocode(place.path) {
            // 防止同名地点被解析到很远的地方：结果必须离上级行政区中心不太远。
            let acceptable: Bool
            if let fallback {
                acceptable = Geo.distanceKm(from: fallback, to: found) <= 400
            } else {
                acceptable = true
            }
            if acceptable {
                return PickedPlace(name: place.path, latitude: found.latitude, longitude: found.longitude, note: nil)
            }
        }

        if let fallback {
            let parent = place.fallbackName ?? "上级行政区"
            return PickedPlace(
                name: place.path,
                latitude: fallback.latitude,
                longitude: fallback.longitude,
                note: "没有查到这个地点的精确位置，暂以\(parent)的中心点代替"
            )
        }
        return nil
    }

    /// 联网把地名文字解析成坐标。
    static func geocode(_ text: String) async -> CLLocationCoordinate2D? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.region = MapDefaults.chinaRegion
        guard let response = try? await MKLocalSearch(request: request).start(),
              let item = response.mapItems.first
        else { return nil }
        let coordinate = item.location.coordinate
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
}

/// 按经纬度联网反查所在地（Apple 地图）。
enum ReverseGeocoder {
    /// 返回中文地址；海域、无人区或没有网络时可能查不到，返回 nil。
    static func address(latitude: Double, longitude: Double) async -> String? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
        request.preferredLocale = Locale(identifier: "zh_CN")
        guard let items = try? await request.mapItems, let item = items.first else { return nil }

        if let text = item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true),
           !text.isEmpty {
            return text
        }
        if let text = item.address?.fullAddress, !text.isEmpty {
            return text.replacingOccurrences(of: "\n", with: " ")
        }
        return item.name
    }
}

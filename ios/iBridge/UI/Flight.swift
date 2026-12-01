import SwiftUI
import UIKit

// "Row to thread" (M8-MotionTheme): a row's photo and name travel to the page it opens, for 500 ms on the measured table.
// Apple's push can't carry these timings, so the push is instant and this plays over it. The way back is iOS's own.

@MainActor @Observable
final class Flight {
    static let shared = Flight()

    struct Job {
        var picture: UIImage
        var photoFrom: CGRect
        var nameFrom: CGRect
        var name: String
        var initials: String
        var tint: Color
        var image: UIImage?
        var contact: Bool
        var start = Date()
    }

    private(set) var job: Job?
    /// Where photos and names are, in the window. Written while scrolling, read only by a flight.
    @ObservationIgnored fileprivate var frames: [String: CGRect] = [:]

    /// [key]: the row's marks. [contact]: opens the contact's page, else the conversation.
    func go(_ key: String, name: String, tint: Color, image: UIImage?, contact: Bool, push: () -> Void) {
        guard Motion.active, !Motion.calm, Motion.frozen == nil, job == nil, let photo = frames[key + ".photo"],
              let title = frames[key + ".name"] ?? frames[key + ".photo"], let window = Appearance.windows.first(where: \.isKeyWindow)
        else { push(); return }
        let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
        frames["page.photo"] = nil
        frames["page.name"] = nil
        job = Job(picture: picture, photoFrom: photo, nameFrom: title, name: name, initials: Fmt.initials(name), tint: tint, image: image, contact: contact)
        UIView.setAnimationsEnabled(false)
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, push)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { UIView.setAnimationsEnabled(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.52) { self.job = nil }
    }
}

extension View {
    /// Where a flight starts or lands.
    func flightMark(_ key: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Flight.shared.frames[key] = $0 }
            .onDisappear { Flight.shared.frames[key] = nil }
    }
}

struct FlightLayer: View {
    var body: some View {
        if let job = Flight.shared.job {
            GeometryReader { g in
                Clip(start: job.start, length: 0.5) { t in
                    let p = Table.at(t, Table.fly, 0.5) / 100
                    let photo = Self.mix(job.photoFrom, photoTarget(job, g.size), p)
                    let nameTo = Flight.shared.frames["page.name"] ?? CGRect(x: 0, y: job.contact ? 430 : 106, width: g.size.width, height: 20)
                    let name = CGPoint(x: job.nameFrom.midX + (nameTo.midX - job.nameFrom.midX) * p, y: job.nameFrom.midY + (nameTo.midY - job.nameFrom.midY) * p)
                    let size: CGFloat = job.contact ? 34 : 16
                    ZStack {
                        Image(uiImage: job.picture).resizable()
                            .mask {
                                Rectangle().overlay(alignment: .topLeading) {
                                    hole(job.photoFrom)
                                    hole(job.nameFrom)
                                }
                                .compositingGroup()
                            }
                            .opacity(1 - Table.ramp(t, 0.05, 0.4))
                        face(job, photo, corner: job.contact ? (1 - p) * startCorner(job) : photo.width / 2)
                            .opacity(job.contact ? 1 - Table.ramp(t, 0.4, 0.5) : 1)
                        Text(job.name).font(.app(size, job.contact ? .bold : .semibold)).foregroundStyle(Palette.ink)
                            .lineLimit(1).fixedSize()
                            .scaleEffect((17 / size) + (1 - 17 / size) * p)
                            .position(name)
                    }
                    .environment(\.layoutDirection, .leftToRight) // the marks are in window coordinates
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle()) // no swipe back or tap under a picture that still fades
            .accessibilityHidden(true)
        }
    }

    private func startCorner(_ job: Flight.Job) -> CGFloat {
        job.photoFrom.width == job.photoFrom.height ? job.photoFrom.width / 2 : 18 // a favorite's poster
    }

    private func photoTarget(_ job: Flight.Job, _ size: CGSize) -> CGRect {
        if job.contact { return CGRect(x: 0, y: 0, width: size.width, height: 452) }
        return Flight.shared.frames["page.photo"] ?? CGRect(x: size.width / 2 - 19, y: 64, width: 38, height: 38)
    }

    private func hole(_ r: CGRect) -> some View {
        Rectangle().frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).blendMode(.destinationOut)
    }

    private func face(_ job: Flight.Job, _ r: CGRect, corner: CGFloat) -> some View {
        ZStack {
            job.tint
            if let image = job.image {
                Color.clear.overlay(alignment: job.contact ? .top : .center) { Image(uiImage: image).resizable().scaledToFill() }
            } else if job.initials.isEmpty {
                Image(systemName: "person.fill").font(.system(size: r.width * 0.42)).foregroundStyle(.white)
            } else {
                Text(job.initials).font(.app(18, .semibold)).scaleEffect(min(r.width, r.height) / 48).foregroundStyle(.white)
            }
        }
        .frame(width: max(r.width, 1), height: max(r.height, 1))
        .clipShape(RoundedRectangle(cornerRadius: max(corner, 0)))
        .position(x: r.midX, y: r.midY)
    }

    private static func mix(_ a: CGRect, _ b: CGRect, _ p: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p,
               width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p)
    }
}

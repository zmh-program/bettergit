import SwiftUI
import UIKit

// A picture that is a part of a change, at the place of its lines.
struct BlobPicture: View {
    let place: FileModel.Place
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var image: UIImage?
    @State private var isMissing = false

    // Known before it is there, so nothing moves when it comes.
    static let height: CGFloat = 240

    var body: some View {
        Button {
            stage.open(.file(place))
        } label: {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                        .transition(.opacity)
                } else if isMissing {
                    Text("This picture can’t be shown.").font(.footnote).foregroundStyle(Color.muted)
                } else {
                    Patience { ProgressView() }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .accessibilityLabel(place.name)
        .accessibilityHint("Shows the picture on a page of its own")
        .task(id: place) {
            guard image == nil, let sha = place.sha else { return }
            let data = try? await pocket.reading.data(place.project, sha: sha)
            let found = if let data { await ReviewImages.shared.picture(data, width: 400) } else { UIImage?.none }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { (image, isMissing) = (found, found == nil) }
        }
    }
}

// A file that is no text: a picture to look at closely, or only its size.
struct BytesPage: View {
    let data: Data
    let name: String
    @State private var image: UIImage?
    @State private var isMissing = false

    var body: some View {
        Group {
            if let image {
                ZoomPage(image: image).ignoresSafeArea().accessibilityLabel(name).accessibilityAddTraits(.isImage)
            } else if isMissing {
                Message(
                    title: "No Preview", symbol: "doc",
                    detail: "\(data.count.formatted(.byteCount(style: .file))) that can’t be read as text.")
            } else {
                Patience { ProgressView() }
            }
        }
        .task {
            image = await ReviewImages.shared.picture(data, width: 1_200)
            isMissing = image == nil
        }
    }
}

// A picture from a comment, large enough to read what is on it.
struct PictureSheet: View {
    let media: Media
    @State private var image: UIImage?
    @State private var isMissing = false

    init(_ media: Media) {
        self.media = media
        _image = State(initialValue: ReviewImages.shared.cached(media.url))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    ZoomPage(image: image).ignoresSafeArea().accessibilityLabel(media.name)
                        .accessibilityAddTraits(.isImage)
                } else if isMissing {
                    Message(title: "Couldn’t Load the Picture", symbol: "photo")
                } else {
                    Patience { ProgressView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface.ignoresSafeArea())
            .navigationTitle(media.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                CloseButton()
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        if let image {
                            ShareLink(
                                item: Image(uiImage: image),
                                preview: SharePreview(media.name, image: Image(uiImage: image)))
                            Button("Copy Picture", systemImage: "doc.on.doc") { UIPasteboard.general.image = image }
                        }
                        Button("Open in Browser", systemImage: "arrow.up.right") {
                            UIApplication.shared.open(media.url)
                        }
                    }
                }
            }
        }
        .task {
            // What the page shows is only as sharp as the page needs it.
            let large = await ReviewImages.shared.large(media.url)
            guard !Task.isCancelled else { return }
            image = large ?? image
            isMissing = image == nil
        }
    }
}

// Follows two fingers, and goes near with two taps.
private struct ZoomPage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomView { ZoomView() }
    func updateUIView(_ view: ZoomView, context: Context) { view.show(image) }
}

private final class ZoomView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private var fitted = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        // A sharper version of the same takes its place without a move.
        let isSame = picture.image.map {
            abs($0.size.width / $0.size.height - image.size.width / image.size.height) < 0.02
        }
        picture.image = image
        if isSame != true { fitted = .zero }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = picture.image, bounds.width > 0, image.size.width > 0 else { return }
        if fitted != bounds.size {
            fitted = bounds.size
            zoomScale = 1
            let room = bounds.inset(by: safeAreaInsets).insetBy(dx: 12, dy: 12)
            let share = min(room.width / image.size.width, room.height / image.size.height)
            // A tall picture is read from its top at the full width, and a small one is not blown up.
            let scale = min(max(share, min(room.width / image.size.width, 1)), 2)
            picture.frame = CGRect(
                x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            contentSize = picture.frame.size
            maximumZoomScale = max(4, 2 / scale)
            centre()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }
        centre()
    }

    private func centre() {
        let (width, height) = (picture.frame.width, picture.frame.height)
        let insets = UIEdgeInsets(
            top: max((bounds.height - height) / 2, safeAreaInsets.top + 12),
            left: max((bounds.width - width) / 2, 0),
            bottom: max((bounds.height - height) / 2, safeAreaInsets.bottom + 12),
            right: max((bounds.width - width) / 2, 0))
        if contentInset != insets { contentInset = insets }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard zoomScale < 1.5 else { return setZoomScale(1, animated: true) }
        let (point, scale) = (tap.location(in: picture), CGFloat(2.5))
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(
            to: CGRect(
                x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
            animated: true)
    }
}

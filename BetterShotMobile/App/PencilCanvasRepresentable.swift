import PencilKit
import SwiftUI
import UIKit

/// The markup tools the studio offers. Pen and eraser flow through
/// PencilKit ink; arrow, circle, and redact are captured as vector shapes
/// above the canvas.
enum MarkupTool: Equatable {
    case pen
    case eraser
    case arrow
    case circle
    case redact

    var usesInk: Bool { self == .pen || self == .eraser }
    var capturesShapes: Bool { !usesInk }
}

/// Pen colors that stay readable on light and dark interfaces.
enum PenColor: String, CaseIterable {
    case red
    case amber
    case blue

    var uiColor: UIColor {
        switch self {
        case .red: .systemRed
        case .amber: .systemOrange
        case .blue: .systemBlue
        }
    }
}

/// The PencilKit canvas. `drawingPolicy` (the modern API; the old finger
/// drawing flag is long deprecated) switches between finger and pencil
/// input: pencil-only keeps palms from inking while fingers still browse,
/// and any-input keeps the studio fully usable without an Apple Pencil.
struct PencilCanvasRepresentable: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let tool: MarkupTool
    let penColor: PenColor
    let pencilOnly: Bool
    var onStrokeEnded: ((CGPoint) -> Void)?

    func makeUIView(context: Context) -> PKCanvasView {
        let view = PKCanvasView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.isOpaque = false
        view.drawing = drawing
        applyTool(to: view)
        view.drawingPolicy = activePolicy
        context.coordinator.canvas = view
        context.coordinator.parent = self
        return view
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if view.drawing != drawing {
            view.drawing = drawing
        }
        applyTool(to: view)
        view.drawingPolicy = activePolicy
        // Shape tools capture input in the SwiftUI layer above the canvas,
        // so the canvas steps aside while a shape is active.
        view.isUserInteractionEnabled = tool.usesInk
    }

    private var activePolicy: PKCanvasViewDrawingPolicy {
        (pencilOnly && tool.usesInk) ? .pencilOnly : .anyInput
    }

    private func applyTool(to view: PKCanvasView) {
        switch tool {
        case .pen:
            view.tool = PKInkingTool(.pen, color: penColor.uiColor, width: 8)
        case .eraser:
            view.tool = PKEraserTool(.bitmap)
        case .arrow, .circle, .redact:
            break
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        weak var canvas: PKCanvasView?
        var parent: PencilCanvasRepresentable?

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent?.drawing = canvasView.drawing
            // The centroid of the newest stroke feeds the next voice pin
            // placement, so "talk while you circle" pins land on the
            // callout that was just drawn.
            guard let handler = parent?.onStrokeEnded,
                  let latest = canvasView.drawing.strokes.last else { return }
            let bounds = latest.renderBounds
            guard !bounds.isNull else { return }
            handler(CGPoint(x: bounds.midX, y: bounds.midY))
        }
    }
}

/// SwiftUI drag layer above the canvas. While a shape tool is active it
/// records one drag as a normalized vector annotation; while pen or eraser
/// is active it lets every touch through to the canvas below.
struct ShapeCaptureLayer: View {
    let tool: MarkupTool
    let imageSize: CGSize
    @Binding var annotations: [MarkupAnnotations.Shape]

    @State private var start: CGPoint?
    @State private var current: CGPoint?

    var body: some View {
        ZStack {
            if let start, let current {
                previewShape(from: start, to: current)
                    .stroke(Color.red, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
        }
        .frame(width: max(imageSize.width, 1), height: max(imageSize.height, 1))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if start == nil { start = value.startLocation }
                    current = value.location
                }
                .onEnded { value in
                    defer {
                        start = nil
                        current = nil
                    }
                    if let origin = start {
                        appendShape(from: origin, to: value.location)
                    }
                }
        )
        .allowsHitTesting(tool.capturesShapes)
    }

    private func previewShape(from: CGPoint, to: CGPoint) -> Path {
        var path = Path()
        switch tool {
        case .arrow:
            path.move(to: from)
            path.addLine(to: to)
        case .circle:
            let radius = max(hypot(to.x - from.x, to.y - from.y) / 2, 1)
            let center = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2))
        default:
            path.addRect(rect(from: from, to: to))
        }
        return path
    }

    private func appendShape(from: CGPoint, to: CGPoint) {
        let width = max(imageSize.width, 1)
        let height = max(imageSize.height, 1)
        let a = CGPoint(x: from.x / width, y: from.y / height)
        let b = CGPoint(x: to.x / width, y: to.y / height)
        switch tool {
        case .arrow:
            annotations.append(.arrow(.init(from: a, to: b)))
        case .circle:
            let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let radius = max(abs(b.x - a.x), abs(b.y - a.y)) / 2
            annotations.append(.circle(.init(center: center, radius: radius)))
        case .redact:
            let rect = rect(from: a, to: b)
            guard rect.width > 0.005, rect.height > 0.005 else { return }
            annotations.append(.redaction(.init(rect: rect)))
        default:
            break
        }
    }

    private func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

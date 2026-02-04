import SwiftUI

struct KnobView: View {
    @Binding var value: Double // 0.0 to 1.0
    @Binding var isEnabled: Bool
    
    // Internal state for drag gestures
    @State private var dragStartValue: Double = -1.0
    
    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            
            ZStack {
                // Background
                Circle()
                    .fill(
                        RadialGradient(
                            gradient: Gradient(colors: isEnabled ? [Color.blue.opacity(0.7), Color.blue] : [Color.blue.opacity(0.3), Color.blue.opacity(0.5)]),
                            center: .center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                    .saturation(isEnabled ? 1.0 : 0.6)
                    .brightness(isEnabled ? 0.0 : -0.2)
                    .shadow(color: .black.opacity(0.2), radius: 2, x: 0, y: 2)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.2), lineWidth: 1)
                    )
                
                // Indicators / Notches on the rim (optional decoration)
                ForEach(0..<12) { i in
                    Rectangle()
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 2, height: size * 0.05)
                        .offset(y: -radius + size * 0.025)
                        .rotationEffect(.degrees(Double(i) * 30))
                }
                
                // Direction Arrow (Diameter style)
                ZStack {
                    // The line across (diameter), centered
                    // Length matches the original tip distance (0.35 radius * 2 = 0.7)
                    Capsule()
                        .fill(Color.white.opacity(isEnabled ? 1.0 : 0.6))
                        .frame(width: size * 0.04, height: size * 0.7)
                    
                    // The arrowhead at the top
                    // Offset calculation to keep tip at radius 0.35:
                    // Triangle is centered. Top of triangle is at -height/2.
                    // We want top at -0.35.
                    // Offset Y = -0.35 + height/2
                    // Height = 0.12 -> Offset = -0.35 + 0.06 = -0.29
                    Triangle()
                        .fill(Color.white.opacity(isEnabled ? 1.0 : 0.6))
                        .frame(width: size * 0.14, height: size * 0.12)
                        .offset(y: -size * 0.29)
                }
                .rotationEffect(Angle(degrees: rotationDegrees))
            }
            .contentShape(Circle()) 
            .onLongPressGesture(minimumDuration: 0.5) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isEnabled.toggle()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isEnabled { return } // Disable drag when disabled
                        
                        if self.dragStartValue == -1.0 {
                            self.dragStartValue = self.value
                        }
                        
                        // Vertical drag: Up increases value, Down decreases
                        // Sensitivity: REDUCED for finer control (0.005 -> 0.002)
                        let sensitivity: Double = 0.002
                        let delta = -Double(gesture.translation.height) * sensitivity
                        let newValue = self.dragStartValue + delta
                        
                        // Clamp
                        self.value = min(max(newValue, 0.0), 1.0)
                    }
                    .onEnded { _ in
                        self.dragStartValue = -1.0
                    }
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }
    
    // Mapping 0.0-1.0 to -135 to +135 degrees
    private var rotationDegrees: Double {
        return -135.0 + (value * 270.0)
    }
    
    // Helper shape
    struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

#Preview {
    @Previewable @State var val = 0.5
    @Previewable @State var enabled = true
    return KnobView(value: $val, isEnabled: $enabled)
        .frame(width: 100, height: 100)
        .padding()
}

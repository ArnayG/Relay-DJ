// swiftc -j 1 Native/StageFilmOptics.swift Tools/check-stage-shaders.swift -o .build/check-stage-shaders
// Compilation only. No window, video reader, textures, command queue or draws.
import Foundation
import Metal

enum StageFilm {}
@main enum StageShaderCheck {
    static func main() throws {
        guard let device=MTLCreateSystemDefaultDevice() else {
            print("No Metal compiler device available")
            exit(2)
        }
        let fragment=try String(contentsOfFile:"Projector/negative.metal",encoding:.utf8)
        let library=try device.makeLibrary(source:StageFilm.optics+"\n"+fragment,options:nil)
        for name in ["negativePrint","relaySplice"] {
            guard library.functionNames.contains(name) else {
                print("Missing Metal entry point",name)
                exit(1)
            }
        }
        print("Metal footage and transition functions compiled. No frames submitted.")
    }
}

import Foundation
@main struct Smoke {
 static func main() async throws {
 let fm=FileManager.default, tmp=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
 try fm.createDirectory(at:tmp,withIntermediateDirectories:false);defer{try? fm.removeItem(at:tmp)}
 let project=tmp.appendingPathComponent("project");try fm.createDirectory(at:project,withIntermediateDirectories:false)
 try Data("private".utf8).write(to:tmp.appendingPathComponent("sentinel"))
 let script="""
 import bpy,os,socket
 from pathlib import Path
 p=Path(os.environ["VIRTUALCHAT_WORKSPACE"])
 for target,mode in [(p.parent/"sentinel","rb"), (p.parent/"outside","wb")]:
     try: open(target,mode)
     except PermissionError: pass
     else: raise AssertionError("sandbox escape")
 try: socket.create_connection(("127.0.0.1",9),timeout=1)
 except PermissionError: pass
 else: raise AssertionError("network enabled")
 bpy.ops.mesh.primitive_uv_sphere_add()
 bpy.ops.wm.save_as_mainfile(filepath=str(p/"sphere.blend"))
 img=bpy.data.images.new("red",width=8,height=8)
 img.generated_color=(1,0,0,1)
 img.filepath_raw=str(p/"image.png"); img.file_format="PNG";img.save()
 scene=bpy.context.scene
 editor=scene.sequence_editor_create()
 strip=editor.strips.new_effect(name="swatch",type="COLOR",channel=1,frame_start=1,frame_end=5)
 strip.color=(0.12,0.48,0.26)
 scene.frame_start=1;scene.frame_end=4
 scene.render.resolution_x=64;scene.render.resolution_y=64;scene.render.resolution_percentage=100
 scene.render.image_settings.file_format="FFMPEG";scene.render.ffmpeg.format="MPEG4";scene.render.ffmpeg.codec="H264"
 scene.render.ffmpeg.audio_codec="NONE";scene.render.filepath=str(p/"clip.mp4")
 bpy.ops.render.render(animation=True)
 assert (p/"clip.mp4").read_bytes()[4:8]==b"ftyp"
 """
 try Data(script.utf8).write(to:project.appendingPathComponent("test.py"))
 let r=try WorkBlenderRunner(root:project), q=try r.prepare(script:"test.py")
 do{print(try await r.execute(q))}catch{print(error.localizedDescription);exit(1)}
 guard fm.fileExists(atPath:project.appendingPathComponent("sphere.blend").path),fm.fileExists(atPath:project.appendingPathComponent("image.png").path) else{exit(2)}
 do{_ = try await r.execute(q);exit(3)}catch{}
 let q2=try r.prepare(script:"test.py");try Data("print(1)".utf8).write(to:project.appendingPathComponent("test.py"))
 do{_ = try await r.execute(q2);exit(4)}catch{}
 try fm.createSymbolicLink(at:project.appendingPathComponent("alias.py"),withDestinationURL:project.appendingPathComponent("test.py"))
 do{_ = try r.prepare(script:"alias.py");exit(5)}catch{}
 print("PASS Blender fixture: blend, PNG, MP4, denied network/private files, symlink, script changes, approval reuse")
 }}

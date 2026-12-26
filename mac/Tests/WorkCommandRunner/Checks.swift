import Foundation
@main struct Main {
 static func main() async throws {
 let fm=FileManager.default, d=fm.temporaryDirectory.appendingPathComponent("work-command-test-"+UUID().uuidString)
 try fm.createDirectory(at:d,withIntermediateDirectories:false);defer{try? fm.removeItem(at:d)}
 let root=d.appendingPathComponent("fixture");try fm.createDirectory(at:root,withIntermediateDirectories:false)
 let external=d.appendingPathComponent("external.txt");try "test".write(to:external,atomically:true,encoding:.utf8)
 func write(_ file:String,_ text:String)throws{try text.write(to:root.appendingPathComponent(file),atomically:true,encoding:.utf8)}
 let runner=try WorkCommandRunner(root:root,timeout:4)
 func run(_ p:String,_ a:[String]) async throws ->String{try await runner.execute(runner.prepare(program:p,args:a))}
 try write("ok.py","""
 import os,socket
 for action in (lambda: open('\(external.path)'), lambda: open('\(external.path)','w'), lambda: socket.socket().bind(('127.0.0.1',0)),lambda:os.fork()):
     try: action()
     except PermissionError: pass
     else: raise RuntimeError('isolation failed')
 print('isolation OK')
 """)
 try write("ok.c","int main(void){return 0;}");try write("ok.swift","let value = 42")
 for (p,a) in [("python3",["ok.py"]),("clang",["-fsyntax-only","ok.c"]),("swift",["-parse","ok.swift"])] {
 let output=try await run(p,a); FileHandle.standardError.write(Data((p+" "+output+"\n").utf8)); guard output.hasPrefix("退出码 0\n") else{throw NSError(domain:p,code:1)}
 }
 if runner.available.contains("node") {
 try write("ok.js","""
 const fs=require('fs'), net=require('net'), cp=require('child_process');
 for(const action of [()=>fs.readFileSync('\(external.path)'),()=>fs.writeFileSync('\(external.path)','bad'),()=>cp.execFileSync('/usr/bin/true')]) {
   let failed=false; try { action() } catch(e){failed=true}; if(!failed) throw Error('isolation failed');
 }
 const server=net.createServer();
 server.on('error',e=>{ console.log('isolation OK'); });
 server.listen(0,'127.0.0.1',()=>{throw Error('network unexpectedly allowed');});
 """)
 for (args, label) in [(["ok.js"],"node execution"),(["--check","ok.js"],"node syntax")] {
   let output=try await run("node",args);FileHandle.standardError.write(Data((label+" "+output+"\n").utf8))
   guard output.hasPrefix("退出码 0\n") else {throw NSError(domain:label,code:1)}
 }
 } else {throw NSError(domain:"Node not available",code:1)}
 try write("loop.py","while True: pass")
 let fast=try WorkCommandRunner(root:root,timeout:0.3)
 let token=try fast.prepare(program:"python3",args:["loop.py"])
 do{_=try await fast.execute(token);fatalError("timeout")}catch{guard error.localizedDescription.contains("超时") else{throw error}}
 let task=Task{try await run("python3",["loop.py"])};try await Task.sleep(nanoseconds:100_000_000);task.cancel()
 do{_=try await task.value;fatalError("cancel")}catch is CancellationError{}
 do{_=try await fast.execute(token);fatalError("replay")}catch{guard error.localizedDescription.contains("失效")else{throw error}}
 print("timeout, cancellation and single-use approval OK")
 }
}

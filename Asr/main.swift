import Foundation

// 转写程序「小望听听转写」。平时由录音程序启动，做完就退出；命令行也能用：
//   --transcribe             处理转写队列
//   --transcribe-add <m4a>…  把录音加入队列并处理
//   --transcribe-retry       没转成的重来一轮
//   --install-model          下载模型

/// 由录音程序启动时，录音程序退出就跟着退出。断点已经落盘，下次接着转。
func quitWithParent() -> DispatchSourceProcess {
    let parent = getppid()
    let src = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
    src.setEventHandler { exit(1) }
    src.resume()
    if getppid() != parent { exit(1) }
    return src
}

let args = Array(CommandLine.arguments.dropFirst())
var code: Int32 = 64
switch args.first {
case "--transcribe":
    let watch = quitWithParent()
    code = Worker.run()
    watch.cancel()
case "--install-model":
    let watch = quitWithParent()
    code = ModelInstaller.install()
    watch.cancel()
case "--transcribe-add" where args.count > 1:
    for path in args.dropFirst() {
        let audio = URL(fileURLWithPath: path)
        print(Queue.enqueue(audio: audio, app: Meta.load(audio)?.app ?? "", notify: false) ? "已入队：\(audio.lastPathComponent)" : "已在队列中，不重复转写：\(audio.lastPathComponent)")
    }
    code = Worker.run()
case "--transcribe-retry":
    Queue.retryFailed()
    code = Worker.run()
default:
    print("用法：--transcribe | --transcribe-add <m4a>… | --transcribe-retry | --install-model")
}
Thread.sleep(forTimeInterval: 0.2)   // 等日志写完
exit(code)

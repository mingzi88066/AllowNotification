// NSBundle.bundleWithPath 返回 nil 可能因为 icli 进程没有这些框架路径。
// 换个思路：直接找 usernotificationsd 的 XPC 接口/存储。
// 真正的问题：横幅“临时/持续”存在哪。先问 UserDefaults 全域里有没有相关键。
var NSUD = ObjC.use('NSUserDefaults');
var d = NSB = null;
// 逐个已知域猜成本太高，先列出 mobile 域里含 banner/notification 的键：
var CF = ObjC.use('NSUserDefaults');
print('done');

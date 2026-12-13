// UNUserNotificationCenter 在。看看它和 usernotificationsd 的设置 XPC 接口：
// 列出 UNUserNotificationCenter 的实例/类方法里与 settings 相关的。
var UNC = ObjC.use('UNUserNotificationCenter');
function dump(cls, name) {
  var out = [];
  var m = cls.$instMethods || [];
  for (var i = 0; i < m.length; i++) {
    var sel = String(m[i].selector || m[i]);
    if (/setting|style|banner|persist|notif/i.test(sel)) out.push('- ' + sel);
  }
  print(name + ' instMethods matching: ' + out.length);
  out.forEach(function (l) { print(l); });
}
dump(UNC, 'UNUserNotificationCenter');

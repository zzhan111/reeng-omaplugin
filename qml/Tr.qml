pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

// 跟随 Omarchy 显示语言；REENG_LANG 可临时覆盖（预览用）。缺的键退回英文，再退回键名。
Singleton {
  id: tr
  readonly property string dir: decodeURIComponent(Qt.resolvedUrl("../i18n").toString().replace(/^file:\/\//, ""))
  property string override: Quickshell.env("REENG_LANG") || Quickshell.env("RECALL_LANG") || ""
  readonly property string lang: override !== "" ? override : (Commons.I18n.language || "en")
  readonly property bool zh: lang.indexOf("zh") === 0

  function parse(text) { try { var o = JSON.parse(text); return o && typeof o === "object" ? o : ({}) } catch (e) { return ({}) } }
  readonly property var enStrings: parse(enFile.text())
  readonly property var langStrings: parse(langFile.text())

  function t(key) {
    var v = langStrings[key]
    if (typeof v === "string" && v.length) return v
    v = enStrings[key]
    if (typeof v === "string" && v.length) return v
    return key
  }

  FileView { id: enFile; path: tr.dir + "/en.json"; blockLoading: true; watchChanges: true; onFileChanged: reload() }
  FileView { id: langFile; path: tr.dir + "/" + tr.lang + ".json"; blockLoading: true; watchChanges: true; onFileChanged: reload() }
}

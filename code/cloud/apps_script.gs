function doPost(e) {
  var lock = LockService.getScriptLock();
  lock.waitLock(5000);
  try {
    var sheet = SpreadsheetApp.getActiveSpreadsheet().getActiveSheet();
    var d = JSON.parse(e.postData.contents);
    sheet.appendRow([
      new Date(),
      d.plate || "UNKNOWN",
      d.status || "IN",
      (d.latency_ms !== undefined) ? d.latency_ms : 0
    ]);
    return ContentService
      .createTextOutput(JSON.stringify({ result: "success", plate: d.plate || "UNKNOWN" }))
      .setMimeType(ContentService.MimeType.JSON);
  } catch (err) {
    return ContentService
      .createTextOutput(JSON.stringify({ result: "error", message: String(err) }))
      .setMimeType(ContentService.MimeType.JSON);
  } finally {
    lock.releaseLock();
  }
}

function doGet(e) {
  var lock = LockService.getScriptLock();
  lock.waitLock(5000);
  try {
    var sheet = SpreadsheetApp.getActiveSpreadsheet().getActiveSheet();
    var cell = sheet.getRange("F1");
    var cmd = String(cell.getValue()).trim().toUpperCase();
    var isOpen = (cmd === "OPEN");
    if (isOpen) {
      cell.setValue("CLOSE"); // 讀後重置避免重複觸發開閘
    }
    return ContentService
      .createTextOutput(JSON.stringify({ remote_gate_cmd: isOpen ? "OPEN" : "CLOSE" }))
      .setMimeType(ContentService.MimeType.JSON);
  } finally {
    lock.releaseLock();
  }
}

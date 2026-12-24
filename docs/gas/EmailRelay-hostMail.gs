/* E-mail relay, Apps Script project "Cacscade Reservations" (Code.gs, v2.17). The project's full source lives only in Apps Script; this file
   holds what v2.17 adds. In doPost, before the unknown_action line:

      if (jsonPayload.action === 'hostMail') {
        return handleHostMail_(jsonPayload);
      }
*/
/* v2.17 - 23 Dec 2026: receipts and ID photos for the host's records. It mails CFG.NOTIFY_EMAIL only; an address in the payload is ignored,
   so a guest's ID can never go to another person by mistake. */
function handleHostMail_(p) {
  if (!relayTokenOk_(p)) return jsonOut_({ result: 'error', message: 'unauthorized' });
  try {
    if (!p.subject || !p.message)
      return jsonOut_({ result: 'error', message: 'missing_subject_or_message' });
    if (MailApp.getRemainingDailyQuota() < 1)
      return jsonOut_({ result: 'error', message: 'quota_exhausted' });
    var files = (Array.isArray(p.attachments) ? p.attachments : []).slice(0, 12).map(function (a) {
      return Utilities.newBlob(Utilities.base64Decode(String(a.b64)), String(a.mime || 'application/octet-stream'), String(a.name || 'file').slice(0, 120));
    });
    MailApp.sendEmail({
      to:          CFG.NOTIFY_EMAIL,
      subject:     String(p.subject),
      body:        String(p.message),
      name:        'Cascade bookings',
      attachments: files
    });
    return jsonOut_({ result: 'success' });
  } catch (e) {
    console.error('[handleHostMail_]', e.message);
    return jsonOut_({ result: 'error', message: 'send_failed' });
  }
}

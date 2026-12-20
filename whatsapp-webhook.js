/* Meta WhatsApp webhook: doğrulama + gelen mesajları Supabase'e yazma (https modülüyle) */
const https = require('https');

const SUPABASE_URL = 'https://qevtvfvtnfhmdamhklme.supabase.co';
const SUPABASE_KEY = 'sb_publishable_xO-zvT70YUFwvXF3WG-kzA_5Uewrten';
const VERIFY_TOKEN = 'Rasitbasar';

function postJson(path, payload) {
  return new Promise((resolve) => {
    try {
      const u = new URL(SUPABASE_URL + path);
      const body = JSON.stringify(payload);
      const req = https.request({
        hostname: u.hostname,
        path: u.pathname + u.search,
        method: 'POST',
        headers: {
          'apikey': SUPABASE_KEY,
          'Content-Type': 'application/json',
          'Content-Length': Buffer.byteLength(body)
        },
        timeout: 8000
      }, (res) => {
        res.on('data', () => {});
        res.on('end', () => resolve(res.statusCode));
      });
      req.on('error', () => resolve(0));
      req.on('timeout', () => { req.destroy(); resolve(0); });
      req.write(body);
      req.end();
    } catch (e) { resolve(0); }
  });
}

exports.handler = async (event) => {
  if (event.httpMethod === 'GET') {
    const q = event.queryStringParameters || {};
    if (q['hub.mode'] === 'subscribe' && q['hub.verify_token'] === VERIFY_TOKEN) {
      return { statusCode: 200, headers: { 'Content-Type': 'text/plain' }, body: String(q['hub.challenge'] || '') };
    }
    return { statusCode: 403, body: 'forbidden' };
  }

  if (event.httpMethod === 'POST') {
    try {
      const raw = event.body || '{}';
      const body = JSON.parse(event.isBase64Encoded ? Buffer.from(raw, 'base64').toString('utf8') : raw);
      for (const entry of (body.entry || [])) {
        for (const ch of (entry.changes || [])) {
          const v = ch.value || {};
          const contacts = v.contacts || [];
          for (const m of (v.messages || [])) {
            const from = m.from || '';
            if (!from) continue;
            const name = ((contacts.find(c => c.wa_id === from) || {}).profile || {}).name || '';
            let text = '';
            if (m.type === 'text') text = (m.text || {}).body || '';
            else if (m.type === 'button') text = (m.button || {}).text || '';
            else if (m.type === 'interactive') {
              const i = m.interactive || {};
              text = (i.button_reply || {}).title || (i.list_reply || {}).title || '';
            } else {
              text = '[' + m.type + ']';
            }
            await postJson('/rest/v1/rpc/wa_inbound', { p_phone: from, p_name: name, p_text: text });
          }
        }
      }
    } catch (e) { /* her zaman 200 dön */ }
    return { statusCode: 200, body: 'ok' };
  }

  return { statusCode: 200, body: 'ok' };
};

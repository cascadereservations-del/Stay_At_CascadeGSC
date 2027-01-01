/* Cascade Hideaway direct booking site.
   Prices, open dates and bookings come only from the server: availability, rate-card, submit-booking, upload-booking-receipt.
   This file never prices a stay itself. */
const SB = 'https://qkgfhsdppslwunarczeq.supabase.co', ANON = 'sb_publishable_JFuRYZ9csmQULcMRmHXDSg_Abo9UeCj';
const MSG = 'https://www.messenger.com/t/699640026568720' /* the short m.me address fails for some guests */, EMAIL = 'cascadereservations@gmail.com';
const RULE = { deposit: 800, longNights: 28, holdDays: 5, maxGuests: 3 }; /* deposit: the rate card's own figure wins when it sends one */
/* What the same nights were seen to cost on Airbnb, for the "you save about" line. It is an estimate, so it hides itself after `days`. */
const RATING = { score: 4.97, count: 70, seen: '2026-12-23' }; /* the last figure seen on Airbnb; the live one replaces it */
const AIRBNB = { night: 1840, weekFactor: 0.9214, seen: '2026-12-23', days: 60 };
const CCS = [['+63', 'PH'], ['+1', 'US'], ['+61', 'AU'], ['+65', 'SG'], ['+44', 'UK'], ['+971', 'AE'], ['+60', 'MY'], ['+62', 'ID'], ['+852', 'HK'], ['+86', 'CN'], ['+91', 'IN'], ['+81', 'JP'], ['+82', 'KR'], ['+66', 'TH'], ['+966', 'SA'], ['+974', 'QA'], ['+49', 'DE'], ['+33', 'FR']];
const MON_L = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const pad = (n) => String(n).padStart(2, '0');
const isoOf = (d) => d.getUTCFullYear() + '-' + pad(d.getUTCMonth() + 1) + '-' + pad(d.getUTCDate());
const utc = (s) => new Date(s + 'T00:00:00Z');
const today = () => isoOf(new Date(Date.now() + 288e5)); /* the date in General Santos, wherever the guest is */
const addDays = (s, n) => !s ? '' : isoOf(new Date(utc(s).getTime() + n * 864e5));
const span = (a, b) => Math.round((utc(b) - utc(a)) / 864e5);
const fmt = (s) => !/^\d{4}-/.test(s || '') ? '' : MON_L[+s.slice(5, 7) - 1].slice(0, 3) + ' ' + +s.slice(8);
const wd = (s) => ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][utc(s).getUTCDay()];
const peso = (v) => '₱' + Number(v).toLocaleString('en-PH');
/* The greeting on the first page. One line, chosen from today's occasion, the weather in General Santos, or the hour.
   Native Filipino protocol: one "po", short, never pushy. To add a day: one row in DAYS, [from, to, icon, words, effect]. */
const ICON = {
  parol: 'M12 3.500l2.200 5 5.300.500-4 3.600 1.200 5.200L12 15l-4.700 2.800 1.200-5.200-4-3.600 5.300-.500zM8.500 18.500l-1 3M15.500 18.500l1 3',
  spark: 'M12 3v5M12 16v5M3 12h5M16 12h5M6 6l2.800 2.800M15.200 15.200L18 18M18 6l-2.800 2.800M8.800 15.200L6 18',
  heart: 'M12 20S4 15.200 4 9.300A4.300 4.300 0 0 1 12 7a4.300 4.300 0 0 1 8 2.300C20 15.200 12 20 12 20z',
  sun: 'M16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0zM12 3v2M12 19v2M3 12h2M19 12h2M5.600 5.600L7 7M17 17l1.400 1.400M18.400 5.600L17 7M7 17l-1.400 1.400',
  moon: 'M20 14.500A8.300 8.300 0 0 1 9.500 4a8.300 8.300 0 1 0 10.500 10.500z',
  cup: 'M5 9.500h11v5a4.500 4.500 0 0 1-4.500 4.500h-2A4.500 4.500 0 0 1 5 14.500zM16 11h1.300a2.300 2.300 0 0 1 0 4.600H16M8.500 3.500c-1 1.200 1 2 0 3.200M12.500 3.500c-1 1.200 1 2 0 3.200',
  rain: 'M7 14.500a4 4 0 0 1 .400-8 5 5 0 0 1 9.400 1.200A3.500 3.500 0 0 1 17 14.500M8.500 17l-1 3M12.500 17l-1 3M16.500 17l-1 3',
  cloud: 'M7 18a4.500 4.500 0 0 1 .400-9 5.500 5.500 0 0 1 10.400 1.300A3.900 3.900 0 0 1 17.500 18z',
  bowl: 'M3.500 11.500h17a8.500 8.500 0 0 1-5 7.500h-7a8.500 8.500 0 0 1-5-7.500zM9 4.500c-1 1.200 1 2 0 3.500M13 4.500c-1 1.200 1 2 0 3.500',
  candle: 'M9 21v-9h6v9zM12 12v-2M12 10c-1.700-1.200-1.700-3 0-5.500 1.700 2.500 1.700 4.300 0 5.500z',
  fish: 'M3 12c3-5 9-6 13-1.500L21 7v10l-5-3.500C12 18 6 17 3 12zM7.500 11.500h.100',
};
const DAYS = [
  ['12-24', '12-25', 'parol', 'Maligayang Pasko po.', 'lights'],
  ['12-31', '01-02', 'spark', 'Masaganang Bagong Taon po.', 'lights'],
  ['02-14', '02-14', 'heart', 'Maligayang Araw ng mga Puso.', ''],
  ['02-27', '02-27', 'spark', 'Maligayang Kalilangan, GenSan.', ''],
  ['06-12', '06-12', 'sun', 'Maligayang Araw ng Kalayaan.', ''],
  ['09-01', '09-05', 'fish', 'Tuna Festival na po sa GenSan.', ''],
  ['11-01', '11-02', 'candle', 'Ingat po sa biyahe ngayong Undas.', ''],
];
/* d is Manila time held in a UTC date; wx is { k: 'rain' | 'hot' | 'grey' | 'fair' | '' } */
function helloNow(d, wx) {
  const y = d.getUTCFullYear(), h = d.getUTCHours(), day = d.getUTCDate(), dow = d.getUTCDay(), md = d.toISOString().slice(5, 10), k = (wx && wx.k) || '', pick = (...a) => a[(day + h) % a.length], say = (i, t, f) => ({ i, t, f: f || '' });
  const on = DAYS.find(([a, b]) => (a <= b ? md >= a && md <= b : md >= a || md <= b)); if (on) return say(on[2], on[3], on[4]);
  /* Easter Sunday, Gregorian */
  const a = y % 19, b = Math.floor(y / 100), c = y % 100, e = (19 * a + b - Math.floor(b / 4) - Math.floor((b - Math.floor((b + 8) / 25) + 1) / 3) + 15) % 30, l = (32 + 2 * (b % 4) + 2 * Math.floor(c / 4) - e - (c % 4)) % 7, m = Math.floor((a + 11 * e + 22 * l) / 451), q = e + l - 7 * m + 114;
  const toEaster = Math.round((Date.UTC(y, Math.floor(q / 31) - 1, (q % 31) + 1) - Date.UTC(y, d.getUTCMonth(), day)) / 864e5);
  if (toEaster === 0) return say('sun', 'Maligayang Pasko ng Pagkabuhay.'); if (toEaster > 0 && toEaster < 4) return say('candle', 'Mapayapang Semana Santa po.');
  if (md.startsWith('05') && dow === 0 && day > 7 && day < 15) return say('heart', 'Para kay Nanay ang araw na ito.');
  if (md.startsWith('06') && dow === 0 && day > 14 && day < 22) return say('heart', 'Para kay Tatay ang araw na ito.');
  if (md >= '12-16' && md <= '12-23') { if (h >= 3 && h < 9) return say('parol', 'Simbang Gabi? Kape po muna.', 'lights'); if (h >= 17 || h % 2) return say('parol', pick('Malapit na po ang Pasko.', 'Paskong-Pasko na po.'), 'lights'); }
  const f = md >= '12-01' && md <= '12-30' ? 'lights' : '';
  if (k === 'rain') return h >= 18 || h < 4 ? say('rain', 'Maulan sa GenSan. Masarap matulog.', 'rain') : say('rain', 'Umuulan po sa GenSan. Kape muna.', 'rain');
  if (k === 'hot' && h >= 10 && h < 17) return say('sun', 'Mainit po sa labas. Malamig dito.', f);
  if (h < 4 || h >= 22) return say('moon', 'Gising pa po kayo? Pahinga na.', f);
  if (h < 6) return say('cup', 'Ang aga po ninyo. Kape muna?', f);
  if (h < 11) return say(...pick(['cup', 'Magandang umaga. Kape po muna?', f], ['sun', 'Magandang umaga. Dahan-dahan lang.', f]));
  if (h < 13) return say('bowl', 'Tanghali na po. Kumain na kayo?', f);
  if (h < 18) return k === 'grey' ? say('cloud', 'Makulimlim po. Masarap umidlip.', f) : say(...pick(['sun', 'Magandang hapon. Idlip po muna?', f], ['cup', 'Magandang hapon. Merienda na po.', f]));
  return say(...pick(['moon', 'Magandang gabi. Pahinga na po.', f], ['moon', 'Kumusta po ang araw ninyo?', f]));
}
/* Microsoft Clarity. Empty = switched off and the guest is never asked. Loads only after the guest says yes; answers are kept on this phone. */
const CLARITY = '';
const track = (n, p) => { try { if (window.CascadeAnalytics) window.CascadeAnalytics.track(n, p || {}); } catch (e) { /* never blocks a booking */ } };
const store = (kind, key, v) => { try { const S = window[kind]; if (v === undefined) return JSON.parse(S.getItem(key)); if (v === null) S.removeItem(key); else S.setItem(key, JSON.stringify(v)); } catch (e) { /* private mode */ } return null; };
/* One request helper: a timeout, and an error that says whether the server answered. */
async function call(url, init, ms) {
  const c = new AbortController(), t = setTimeout(() => c.abort(), ms || 20000);
  let r;
  try { r = await fetch(url, { ...init, signal: c.signal }); } catch (e) { const x = new Error('network'); x.network = true; throw x; } finally { clearTimeout(t); }
  const d = await r.json().catch(() => ({}));
  if (!r.ok || d.ok === false) { const x = new Error(d.error || 'HTTP ' + r.status); x.status = r.status; throw x; }
  return d;
}
const api = {
  blocked: () => call(SB + '/functions/v1/availability', { headers: { apikey: ANON, Authorization: 'Bearer ' + ANON } }, 12000).then((d) => { if (!Array.isArray(d)) throw new Error('no_calendar'); return d.map((e) => [e.checkin_date, e.checkout_date]).filter((e) => e[0] && e[1] && e[0] < e[1]); }), /* an answer cut off on the way is a failure, never an empty calendar */
  quote: (a, b) => call(SB + '/functions/v1/rate-card?checkin=' + a + '&checkout=' + b),
  book: (p) => call(SB + '/functions/v1/submit-booking', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(p) }),
  receipt: (f, name, token) => call(SB + '/functions/v1/upload-booking-receipt', { method: 'POST', headers: { Authorization: 'Bearer ' + token, 'Content-Type': f.type || 'application/octet-stream', 'X-Receipt-Filename': name.replace(/[^\w.-]+/g, '_'), 'X-Pay-Full': 'true' }, body: f }, 60000).catch((e) => { if (e.status === 409) return {}; throw e; }), /* 409 = this booking's receipt is already in */
};
/* A phone photo can be 8 MB: shrink it before sending. The camera's location data is dropped with it. */
async function shrink(f) {
  if (f.size < 15e5 || !/^image\/(jpeg|png|webp)$/.test(f.type) || !window.createImageBitmap) return f;
  try {
    const b = await createImageBitmap(f), k = Math.min(1, 2200 / Math.max(b.width, b.height)), c = document.createElement('canvas');
    c.width = Math.round(b.width * k); c.height = Math.round(b.height * k); c.getContext('2d').drawImage(b, 0, 0, c.width, c.height);
    return await new Promise((ok) => c.toBlob((x) => ok(x || f), 'image/jpeg', 0.88));
  } catch (e) { return f; }
}
const KEY = 'cascade.book.v2', HOLD = 'cascade.hold.v2', MB10 = 10485760; /* the server's own limit for a receipt */
const TAKEN = 'Those dates have just been taken. Please choose new ones.', PAID_TAKEN = 'Someone booked these dates just before you. If you have already paid, please send us your receipt on Messenger, so your host can return your payment or offer you other dates.';
const CLOSED = 'This request is no longer open. If you have already paid, please message us with your receipt and we will sort it out.';
const BIG = 'That file is over 10 MB. Please choose a screenshot of your receipt instead.', TYPE = 'Please choose a JPG, PNG or PDF of your receipt. A screenshot works well.', HEIC = 'That photo is a HEIC file, which we cannot open. Please take a screenshot of it and choose the screenshot.';
const WHO = ['guests', 'name', 'cc', 'phone', 'email', 'mates', 'co2', 'req', 'rq2', 'pay', 'dep']; /* kept with a hold, so it can be finished in another tab */
const KEEP = ['tab', 'step', 'view', 'ci', 'co', 'guests', 'name', 'cc', 'phone', 'email', 'mates', 'co2', 'req', 'rq2', 'pay', 'dep', 'hold', 'posted', 'done'];

/* a 20 px copy of every photo, blurred by site.css: it holds the place until the photo itself is in */
const TINY = { 'bedside-m': 'UklGRoAAAABXRUJQVlA4IHQAAAAQBACdASoLABUAPtFUpEuoJKOhsAgBABoJYgCdMoR3ACFxXel+r+kIkAD+4jlJlXCX3C4cviaVmaI8+RJ2ItnMEMZNJPryNS0quLrU0nrwXo/Ho4//yZvm7kLTWhDVbI8nMBsJA83I0BJjKGOx3CFD7VAAAA==', 'bedside': 'UklGRngAAABXRUJQVlA4IGwAAADwAwCdASoUAA0APtFWo0uoJKMhsAgBABoJQBWABEMr+5UGVIfwn+tMAP7n+PO3d8Bca8Fy7eXZII47merfpYE8/iyaA0sH2KBaxrCummXB2OShvcsL6yKIym6lmFjSv43c/1K/H/RBJxwUEAA=', 'coffee-m': 'UklGRogAAABXRUJQVlA4IHwAAAAQBACdASoLABUAPtFUo0uoJKMhsAgBABoJYwCdMoADgeYpWjm7DhZN4AD+zfkHT/ihnge3vuufgyn/vNkdliduwv9ityb0COQMhaDQgNz2I8qD+tqdmGV8uIwYdilNlnWQw27phN+/5sojxXj9gokv3AQhfJGSiEsBMAAA', 'coffee': 'UklGRnQAAABXRUJQVlA4IGgAAADwAwCdASoUAA0APtFWpEuoJKOhsAgBABoJYwCdG1/AWRKUNMXh74voAP7w+JJZs+moIVIuSt0A36KeaaCMTBypbXiJ+CdBmNR52FsbvgAWUFYYfKe8dN2ugMNn3aBQAzvlH6JLMOAAAA==', 'edsai': 'UklGRnwAAABXRUJQVlA4IHAAAADwAwCdASoUAA0APtFWpEuoJKOhsAgBABoJYwCw7CG6gR99HrBu10sAAP7qewUQizUk1EMRoRswSXoQXlgD65XpONc6uUxPFB5EH6NBISs0Hxlbsnei1Vz7HyFcMG2Ngz6eLcUBx57rzd9ekd9C44wA', 'euphoria': 'UklGRpIAAABXRUJQVlA4IIYAAABwBACdASoUAA4APtFUo0uoJKMhsAgBABoJaACdMoGv/gNpM0y0SsLsKiOXAAD+7NG29vDIDc6rEcnDnd/14Hl/uKvONVnlMHpqTrqE1Lj84rL6MBPKtJvoxrmn+tuSbtSRhAnmIzEThneI8h0r/uTXzEI7F3Z9m6K0r2K7EnJp1yN2E4AAAA==', 'gumasa': 'UklGRnYAAABXRUJQVlA4IGoAAAAwBACdASoUAA0APtFUo0uoJKMhsAgBABoJYgCxDDZDMmFWu6cm1Se+2QAA/uk5WB2L7cKdsZTsaFnZQ8KVX9W6bn01bVBu8EJBB+nHehaM1dg1BHq42cJgUU6MwfbEPeFXsyA+QHnY4HgA', 'kitchen-m': 'UklGRogAAABXRUJQVlA4IHwAAAAwBACdASoLABUAPtFUo0uoJKMhsAgBABoJYgCdMoADTpN4ZYfmpJ7GRUAA/urBBCg52RBI6ijUP+/pzgpONnxFG/ndT41LYVss1focvvMLf7jhTOD++hE2H8ZXh9iw/FYLky/H4Z/GHOa3mhZGRffAAXzcFDUHYP0XpYAA', 'kitchen': 'UklGRnoAAABXRUJQVlA4IG4AAADwAwCdASoUAA0APtFUo0uoJKMhsAgBABoJZQAAW41IywzrkuTPkSmAAP7F2tRZnELExvkkLEc/HI6mw1FLnctjSGjSrhXPupXW9VaYZzrigQDZ5Q1RPLC6/Kc967SQqSLf4Py96v8fq3+2UAkgAA==', 'lake-sebu': 'UklGRngAAABXRUJQVlA4IGwAAABQBACdASoUAA0APtFWo0uoJKMhsAgBABoJZACdH8GJ/gPf/QzRcU0awYsAAP6xYYBHtTZwu36C1mZnfrSGxMiSejkpQ9DvxRalSvH+uDN9pL4X+q8ZZumPYKT+jFsW5RY8FgFIL9t2oFgAAAA=', 'lamps-m': 'UklGRoAAAABXRUJQVlA4IHQAAADQAwCdASoLABUAPtFUo0uoJKMhsAgBABoJQBOgBCs4UfLiL07dX3AA3R/JMX8K08sXgkPbR+jbRwr+7lzvjFobTngxNGp3eV23/WCa0Be/GdXLoMghqyaMDm3WVBlwM6L3vmkkuecB94iIIcbHVCgwCigAAA==', 'lamps': 'UklGRpgAAABXRUJQVlA4IIwAAAAwBACdASoUAA0APtFUo0uoJKMhsAgBABoJYgCdMoR3ACPgu+SEMMLe1CAA/bOCLgE6IYLwHcaw2zOwKyDcZ6p2YMOGgrs8TDzmjVhZax+q+AbqKAN1DTIxDiuFkHb76/QiR1js9H4+m4RGbuYkSS1fUCcBTe1WtV32j/N1gFVnMhwbfnvIA4DbQNfAAA==', 'linen-m': 'UklGRl4AAABXRUJQVlA4IFIAAACwAwCdASoLABUAPtFUo0uoJKMhsAgBABoJYwCdMoADTs8vsxxVYAD+x2hOO7hAqDmG4lIb6WRBtKgE2GM/Fj86QpoIHbN4IMDcAZeGqksUzEAA', 'linen': 'UklGRmYAAABXRUJQVlA4IFoAAADQAwCdASoUAA0APtFWpEuoJKOhsAgBABoJYwCdAB6OwnWGI8ROYqAA/rIEoIAIGkaPiEfynrJxEg2x2QgztGPnbwOkuQMUOZ5lyd0KdJsZUDs0nqHbQTunAAA=', 'mugs-m': 'UklGRmwAAABXRUJQVlA4IGAAAADQAwCdASoLABUAPtFWo0uoJKMhsAgBABoJZQAAWpw8jRD6Y4ILJYAA/tdQinASCiWrYobzGGU6QZ0zvj24D7SfFoq6bH6yYY4/HZ0Nn7ozT0y+enobYKDJJhNBIEMBAAA=', 'mugs': 'UklGRmQAAABXRUJQVlA4IFgAAACwAwCdASoUAA0APtFUo0uoJKMhsAgBABoJZQAAOxl03etOTtrMAAD+ySjoJE3JSNeTCepuS68b+eptoGoSdZS5gz0XhXpr9zBnoFG627JY3CLtrrygAUAA', 'night-m': 'UklGRo4AAABXRUJQVlA4IIIAAAAwBACdASoLABUAPtFWo0uoJKMhsAgBABoJQBOmUI8DBR3/GHIQlwMXx4AAyZcy8lR0q4YFkRF3Q8NmuScz96Xq2eKjtBGh+rzOzyiVw6Fl0BSzUaxMFkcznRlqhzZsr+4CW9usf5msRwt4aw96u73oTLEhjbQH7GCWRXlZn6rm4AAA', 'night': 'UklGRn4AAABXRUJQVlA4IHIAAACQAwCdASoUAA0APtFWo0uoJKMhsAgBABoJQBOgAnZOaHQnf1VgANbpXPbqRiiJrQJZKXz4SDcVyh7O5IULLmQWEg9ZUGYa1cb4yyN9lSkTFo7ps2Ysuy8uvaK3+PW3zxOYE+u+pDj/5hTnJDrZ3Sm+AAA=', 'porch-m': 'UklGRoYAAABXRUJQVlA4IHoAAAAwBACdASoLABUAPtFUo0uoJKMhsAgBABoJQBOmUABWumSUNTDEheWCmwAA/sB0u9vpnj39YuTQ38wlRxh5KXlrpk9zVbXZfpYtBeKZ+NPLbZjL1LLXKjxBL6mTcxuADCW5z29mMMo94ijnhCrbHZjah+DEcxkoIzXAAA==', 'porch': 'UklGRnwAAABXRUJQVlA4IHAAAADwAwCdASoUAA0APtFUo0uoJKMhsAgBABoJQBOmUABF5S6UyJ+D29AAAP7QTWGL1h7rvv6tzq4rTvXk7HuZcI/bn2K3hmd0VjVvUmBko/7HJBVdQzxufuL0Uu6Xol8AbOTggOGKq5hrovsFLl7JoAAA', 'queen-tuna': 'UklGRnYAAABXRUJQVlA4IGoAAAAQBACdASoUAA4APtFUo0uoJKMhsAgBABoJYwCsIExB4VteyrGlUDkMAADdc/Z0V/ygMPi3xQW049eby8T5D8+Y9iKXzqjAAP+rZPe/qAjcTEs1RdkwiS+FRYGghz7VY8lMd/ZQwF/JwAAA', 'rest-m': 'UklGRnIAAABXRUJQVlA4IGYAAAAQBACdASoLABUAPtFUo0uoJKMhsAgBABoJYwCdMoACtQE1EajdKAdKsAD5ts8/ka0Rda7PiIERWyiBi9VzJ2Sb9HtkpOFPyxC/2jjv+qu7BtBj375ionA2eHddyCe0W1AQSwA6AAA=', 'rest': 'UklGRnQAAABXRUJQVlA4IGgAAAAwBACdASoUAAwAPtFWo0uoJKMhsAgBABoJZQCdMoAC2/kVgz18x2utBCgA9D81JUzBys5RCjEZgfbN+NszIBXAMBjdz7w2se0y7h32nb8PUzd7oUQWRmUlbvRKDWuu8GqAyN8DzgAAAA==', 'safi': 'UklGRmoAAABXRUJQVlA4IF4AAACwAwCdASoUAAsAPtFUpEuoJKOhsAgBABoJZAAAT9aBvzQd1VvvgAD+7V/gqL/wrTSNHyJBzdIWzPLOPXroeWP6X5ZfWpBnVbyKwW+gfzGuXlL7kdWMch4k6jD+uAAA', 'sanchez-peak': 'UklGRm4AAABXRUJQVlA4IGIAAACwAwCdASoUAAsAPtFUo0uoJKMhsAgBABoJZQC7AB7HkTvlT+8AAAD+9ZnIP+oCj+8g0u2Sxhc/4Xsf+jno67PZ4AwcFbS6rlD0ZNdYwh1Mu10xZoyHYAcE7wQr/VfSEbLwAA==', 'sarangani-bay': 'UklGRmAAAABXRUJQVlA4IFQAAADwAwCdASoUAAsAPtFUo0uoJKMhsAgBABoJZQC06CKVROr1VUtWolAAAPyO7x/Tej6w7laLA7zweQQ+mPOvU0g0jdwO95mOhjWB2JSD813TE5EAAAA=', 'seven-monkeys': 'UklGRoAAAABXRUJQVlA4IHQAAADwAwCdASoUAA4APtFUpEuoJKOhsAgBABoJYgCdACHcD/jPouEfpWwAAP7vZRkGTwVD7EeDVyY5jhNIXbCeGOr6g2+4yz41STDDAcQRCAVW1BrP2mwQjNofo7RZNcs2NAr8csgbn9oeZjVkTLHUTavxYLgAAA==', 'sg-farm': 'UklGRpwAAABXRUJQVlA4IJAAAACwAwCdASoUAA0APtFUo0uoJKMhsAgBABoJaACdIExCOfa6DtaSMAD9tXXxcNBA4MMqRdvq75NXR2JUYqSSyqQYLH2EJpna7wX0V6OlgnZ1ggWlg+U1MsRqkbR9dfT2AtRB84syiMN9SLMz04fs39XyJFk0hk00Yhl1J3WXD3fBJtw60MsJpYClmbmGARuRcAA=', 'sofa-m': 'UklGRpQAAABXRUJQVlA4IIgAAAAQBACdASoLABUAPtFUo0uoJKMhsAgBABoJYgCdACIB63l6cFb+s1d6AAD+jG7oj9ANQ8iSDJkW31zadne2nRfd3vvHbFuoffBv/SLPZAEJBJp7gRiiatRTvcqCz+rtqFJo3c1IR/FNCm1eakj5NJX/5xBwflXBetucUGGEu0Yh2ufYdc+zgAAA', 'sofa': 'UklGRoYAAABXRUJQVlA4IHoAAADwAwCdASoUAAwAPtFUo0uoJKMhsAgBABoJYgCdACLKQBgd57Y4bjYAAPa4advb6kGawIbgr3G9uRwZQCQmMPVdagcynI8Mi2VEzODf8jtfwCZ8jraJ8z0t3VhhOTlzV1s/8O+SH48MkrHx1I13+5G6BA/qIaIrfJ5AAA==', 'soluna': 'UklGRp4AAABXRUJQVlA4IJIAAABwBACdASoUABAAPtFUo0uoJKMhsAgBABoJZgCdMoLT9A3+iLT+m7d0lmHZAAD+29j6hrd893wulgmotw9TWJfn5FAeK5vjp9v/TNf/qvhZri4p/Y8NJpagx1anUj6jtHIJc0dLUbnFqyKj6oXtf+CRwjNLlFyS4knHeMRACWxsjQaZiJ15Zs4qjYo9RKW7HUAAAA==', 'studio-day-m': 'UklGRpQAAABXRUJQVlA4IIgAAABQBACdASoLABUAPtFWo0uoJKMhsAgBABoJYgCdMoJYAArnGBlTNqjiZNiAAP7FtpFyNIHUZYQzCynd0JpAcDH+XsyPsUPGm3yrSxNKF6TXtRj349FwbC/Vwx74DWqP9YbZvlGtSEhrv/1qUEeo+4WoZRQv6VetzEoWTavvoYlen8iEyMZXQAAA', 'studio-day': 'UklGRpAAAABXRUJQVlA4IIQAAABQBACdASoUAA0APtFUo0uoJKMhsAgBABoJQBOmUGbaaP01XmbT0c+t3n8QAP7nqa7FxtlZjH1JCOpeTPQ5IHta5XB7M5hedM7h4s/kg4Mo2t1TkkJnaJajDY3utDWkBCXdXbr8AZq2e1/f3G/qDH6+Naa7V1FO/BCobuIqXk12PXIAAAA=', 'studio-evening-m': 'UklGRnYAAABXRUJQVlA4IGoAAACwAwCdASoLABUAPtFUo0uoJKMhsAgBABoJZQCdAB478aU6ae5rwADU2aQDXxhlmWcCjJXm496Nx2V6HIrPWmdatLcNol2fjS/mE2cwZAyLq5TIy18c3HBwfCox02mEXNVAvpNNkSA2+AAA', 'studio-evening': 'UklGRn4AAABXRUJQVlA4IHIAAACQAwCdASoUAA0APtFUo0uoJKMhsAgBABoJYwCdABuMaE6idIuQAMwksjwGhs6B1De7aOEhGLtldBtV8GidxspJZ7sFUKRx0LrbOA4/8QGuRRbmAXlZbCjmj9b4hw9cL4Q65+7YT+CbXTbwsby6CH2EAAA=', 'towels-m': 'UklGRngAAABXRUJQVlA4IGwAAAAQBACdASoLABUAPtFUpEuoJKOhsAgBABoJZQCsACFZuh2mEMzhq6GK4AD+12DOt8SBoGmD2EFu1ZCEV+E8bBkDwzoMx2ssmzH9nfZTSg2H96MY26ohCGnRNx9fh9WHAF4pLInsURJJnXSgAAA=', 'towels': 'UklGRogAAABXRUJQVlA4IHwAAAAwBACdASoUAAwAPtFUo0uoJKMhsAgBABoJZQC06YyK1Xj4QganBZYxFgAA/ueSwYtfYBDqElj/efUoAVnrgC5SR1hTYvyTCTQxTqQ6Je4KCuxKa13bfA8wuxgAuPYLSzr7QhX1fAHPbhvquVV1fLQ6pWjpvWyPNjfE+YAA', 'valley-high': 'UklGRnoAAABXRUJQVlA4IG4AAABQAwCdASoUAA0APtFUo0uoJKMhsAgBABoJQBYdgbFDyaaj4AD8EQBX/1TN/Ld6f6kqnwIQ0h8ETlceJnbHiSmdmBkpspbzmKEnAY0407S8RR7tfMlHBrSxHPdfKQRUdX00l7LhkdU0mTj5hoAAAA==' };
const NARROW = '(max-aspect-ratio:66/100)'; /* the phone files of the places are cut to 7:10; a wider screen needs the whole photo */
/* Save Data or a 2G line: no photo is fetched before it is opened */
const thrifty = () => { const c = navigator.connection; return !!c && (c.saveData || /2g/.test(c.effectiveType || '')); };

class Site extends window.DCLogic {
constructor() {
  super();
  this.state = { tab: 'home', step: 1, view: today().slice(0, 7), ci: '', co: '', guests: 2, name: '', cc: '+63', phone: '', email: '', mates: ['', ''], co2: false, req: '', rq2: false, pay: 'g', dep: 0, hold: null, posted: null, done: null,
    shot: 0, place: 0, story: 0, copied: '', zoom: false, q: false, big: false, rec: null, busy: '', err: {}, note: '', back: false, q1: null, qErr: 0, blocked: [], cal: '' };
  this.got = {}; this.full = {}; this.soft = {}; this.seen = {}; this.bad = {}; this.at = {}; this.near = []; this.warms = [];
}
/* fetches and decodes one photo. A failed one leaves its stand-in up and is tried again while it is open, on the next visit, and when the line is back */
get(src, low) {
  if (this.got[src]) return; const i = this.got[src] = new Image(); if (low) i.fetchPriority = 'low'; i.src = src;
  i.decode().catch((e) => { if (!i.naturalWidth) throw e; }).then(() => { this.full[src] = 1; this.bad = {}; if (src === this.cur) this.render(); else this.warm(); }, () => {
    delete this.got[src]; this.bad[src] = 1; if (src === this.first) this.first = '';
    if (src === this.cur) { this.render(); clearTimeout(this.again); this.again = setTimeout(() => { if (src === this.cur) this.get(src); }, 3000); } else this.warm();
  });
}
/* the photo of the open screen. It gets its address only when it is ready to paint, so it fades in over its stand-in and never pops;
   the first one of a visit is already on its way (index.html) and shows as it comes in */
pic(src, on, want) {
  if (on && want && this.cur !== src) { this.first ??= src; this.soft[src] = !this.full[src]; this.cur = src; this.get(src); }
  return (this.full[src] || src === this.first) && (this.seen[src] || (on && want)) ? (this.seen[src] = 1, src) : null;
}
/* ahead of the guest, one at a time: the next photo, the one before, then (page at rest) the first photo of every tab */
warm() {
  if (!this.loaded || !this.full[this.cur] || thrifty()) return;
  const need = (x) => !this.full[x] && !this.bad[x], src = this.near.find(need) || (this.rested && this.warms.find(need)); if (src) this.get(src, !this.near.includes(src));
}
ready() {
  const mq = matchMedia('(max-width:760px)'); mq.addEventListener('change', () => { this.phone = mq.matches; this.render(); });
  this.gestures(); this.nudge(); this.consent();
  window.addEventListener('resize', () => this.fit()); if (document.fonts) document.fonts.ready.then(() => { this.fonts = 1; this.fit(); });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') { if (this.state.big) this.setState({ big: false }); else if (this.state.q) this.setState({ q: false }); else if (this.state.zoom) this.setState({ zoom: false }); } });
  window.addEventListener('popstate', () => this.route());
  window.addEventListener('online', () => { if (this.state.cal !== 'ok') this.loadCal(); });
  this.route(true); this.loadCal(); this.quote(); this.facts(); this.weather();
  matchMedia(NARROW).addEventListener('change', () => this.render());
  const go = () => { this.loaded = true; this.warm(); setTimeout(() => (window.requestIdleCallback || setTimeout)(() => { this.rested = true; this.warm(); }), 1200); };
  window.addEventListener('online', () => { this.bad = {}; this.get(this.cur); this.warm(); });
  if (document.readyState === 'complete') go(); else window.addEventListener('load', go);
}
/* ---------- visitor analytics, only with a yes ---------- */
consent() { if (!CLARITY || window.top !== window) return; const v = store('localStorage', 'cascade.analytics'); if (v === null || v === undefined) setTimeout(() => this.setState({ ask: true }), 2500); else if (v) this.clarity(); }
choose(v) { store('localStorage', 'cascade.analytics', v); this.setState({ ask: false }); if (v) this.clarity(); this.nudge(); }
clarity() {
  if (window.clarity) return; const c = window.clarity = function () { (c.q = c.q || []).push(arguments); };
  c('consentv2', { ad_Storage: 'denied', analytics_Storage: 'granted' });
  const el = document.createElement('script'); el.async = true; el.src = 'https://www.clarity.ms/tag/' + CLARITY; document.head.appendChild(el);
}
/* ---------- one swipe path through the whole site: home, studio photos, rest, stories, places, reserve ---------- */
step(d) {
  const s = this.state, path = [['home', 1], ['studio', this.cnt[0], 'shot'], ['rest', 1], ['reviews', this.cnt[1], 'story'], ['nearby', this.cnt[2], 'place'], ['reserve', 1]];
  let t = path.findIndex((x) => x[0] === s.tab), i = (path[t][2] ? s[path[t][2]] : 0) + d;
  if (i < 0 || i >= path[t][1]) { t += d; if (!path[t]) return null; i = d > 0 ? 0 : path[t][1] - 1; }
  return { tab: path[t][0], i, ...(path[t][2] ? { [path[t][2]]: i } : {}) };
}
flow(d) {
  const s = this.state, n = s.q || s.zoom || s.big ? null : this.step(d); if (!n) return; delete n.i;
  this.setState({ ...n, ...(n.tab === 'reserve' && s.done ? this.fresh() : {}) });
}
/* listens on the page, so a swipe that starts on words, dots or the menu counts too; the outer 20 px belong to the phone's own Back gesture */
gestures() {
  let z = null;
  const ok = (e, x) => x > 20 && x < innerWidth - 20 && !e.target.closest('.qs, .qsb, .qf, .ask, input, select, textarea');
  const end = (x, y) => {
    if (!z) return; const dx = x - z.x, dy = y - z.y, fast = Math.abs(dx) / Math.max(1, Date.now() - z.t) > .35, card = z.card; z = null;
    if (Math.abs(dx) < (fast ? 24 : 44) || Math.abs(dx) < Math.abs(dy) * 1.3) return;
    this.learned(); this.swiped = Date.now();
    if (!card) this.flow(dx < 0 ? 1 : -1); else if (this.onSwipe) this.onSwipe(dx, dy);
  };
  const from = (e, p) => { z = ok(e, p.clientX) ? { x: p.clientX, y: p.clientY, t: Date.now(), card: !!e.target.closest('.card') } : null; };
  document.addEventListener('touchstart', (e) => { if (e.touches.length === 1) from(e, e.touches[0]); else z = null; }, { passive: true });
  document.addEventListener('touchend', (e) => end(e.changedTouches[0].clientX, e.changedTouches[0].clientY), { passive: true });
  document.addEventListener('touchcancel', () => { z = null; }, { passive: true });
  document.addEventListener('pointerdown', (e) => { if (e.pointerType === 'mouse' && e.button === 0) { from(e, e); if (z && z.card) z = null; } });
  document.addEventListener('pointerup', (e) => { if (e.pointerType === 'mouse') end(e.clientX, e.clientY); });
}
/* a quiet hint on the first page: comes after 8 seconds, stays until the guest moves on, never returns after a swipe */
learned() { this.knows = true; store('sessionStorage', 'cascade.swipe', 1); clearTimeout(this.nt); if (this.state.hint) this.setState({ hint: false }); }
nudge() {
  clearTimeout(this.nt); if (this.state.hint) this.setState({ hint: false });
  if (this.state.tab !== 'home' || this.knows || store('sessionStorage', 'cascade.swipe') || !matchMedia('(pointer:coarse)').matches) return;
  this.nt = setTimeout(() => { const s = this.state; if (s.q || s.ask) return this.nudge(); this.setState({ hint: true }); }, 8000);
}
/* ---------- the layout keeper: after every change it measures the words, buttons and menus on the screen. When two of them come too close,
   it steps up one level (site.css, html[data-fit]): 1 = greeting on one row, 2 to 6 = smaller words, from 4 = no line under the title. ---------- */
fit() {
  const R = document.documentElement, ch = document.querySelector('.ch'), s = this.state; if (!ch || s.q || s.zoom || s.big) return;
  const W = ch.clientWidth, H = ch.clientHeight, key = [s.tab, s.shot, s.place, s.story, s.step, W, H, this.said, this.fonts || 0, !!s.ci, !!s.co].join('|'); if (this.fitK === key) return; this.fitK = key;
  /* layout boxes, so an entrance animation in progress does not count */
  const box = (e) => { let l = 0, t = 0; for (let n = e; n && n !== ch; n = n.offsetParent) { l += n.offsetLeft; t += n.offsetTop; } const o = { l, t, r: l + e.offsetWidth, b: t + e.offsetHeight, e };
    if (e.matches('.tx>*, .res>*, .foot p')) { const g = document.createRange(); g.selectNodeContents(e); const a = g.getBoundingClientRect(), b = e.getBoundingClientRect(); if (a.width) { o.l = l + a.left - b.left; o.r = o.l + a.width; } } /* the words, not the empty space beside them */
    return o; };
  const GAP = 8, home = s.tab === 'home', groups = () => {
    const g = ['header.bar>*', '.lock>*', '.tx>*', '.big>*', '.res>*', '.foot>*:not(.nop), .foot .strip, .foot .rnd', '.abn', '.card', '.fnav'].map((q) => [...ch.querySelectorAll(q)].filter((e) => e.offsetWidth && e.offsetHeight).map(box));
    if (home && W <= 760) g.push([{ l: 0, r: W, t: H - 110, b: H - 84 }]); /* the row kept for "Swipe to see more" */
    const lock = ch.querySelector('.lock'); if (lock) g.push([{ l: 0, r: W, t: W <= 760 ? box(lock).b + 24 : H * .82, b: H }]); /* on a phone: the mug and its steam */
    return g;
  };
  const bad = () => {
    const g = groups(), all = g.flat();
    let n = 0; if (all.some((a) => a.e && (a.b > H || (a.e.matches('.lock>h1, .tx>*, .big>*, .res>*') && a.e.scrollWidth > a.e.clientWidth + 2)))) n += 5;
    if ([...ch.querySelectorAll('.lock h1 span, .lock .g span')].some((e) => e.offsetWidth > W - (e.closest('.g') ? 88 : 20))) n += 5;
    g.forEach((a, i) => g.slice(i + 1).forEach((b) => a.forEach((p) => b.forEach((q) => { if (p.l < q.r && q.l < p.r && p.t < q.b + GAP && q.t < p.b + GAP) n++; }))));
    return n;
  };
  const set = (n) => { if (n) R.dataset.fit = n; else delete R.dataset.fit; }; let best = 0, least = 1e9;
  for (let n = 0; n <= 6 && least; n++) { set(n); const b = bad(); if (b < least) { least = b; best = n; } }
  set(best);
}
/* ---------- addresses: the phone's Back button moves one screen back ---------- */
hash() { const s = this.state; return s.q ? 'questions' : s.tab === 'reserve' ? (['', 'reserve', 'details', 'payment', 'pay', 'thank-you'][s.step]) : s.tab === 'nearby' ? 'discover' : s.tab === 'home' ? '' : s.tab; }
onState() {
  const s = this.state, h = this.hash(), cur = location.hash.slice(1);
  if (h !== cur && !this.routing) history.pushState(null, '', h ? '#' + h : location.pathname + location.search);
  const keep = {}; KEEP.forEach((k) => { keep[k] = s[k]; }); store('sessionStorage', KEY, keep);
}
route(first) {
  const h = location.hash.slice(1), step = { reserve: 1, details: 2, payment: 3, pay: 4, 'thank-you': 5 }[h], s = this.state, n = { q: false, zoom: false, big: false };
  if (h === 'questions' || h === 'faq') n.q = true;
  else if (step) {
    n.tab = 'reserve';
    n.step = s.done ? (step === 5 ? 5 : 1) : Math.min(step === 5 ? 1 : step, !(s.ci && s.co) ? 1 : !this.valid(s).ok ? 2 : 4);
    if (s.done && n.step === 1) Object.assign(n, this.fresh());
  } else if (/^book|^calendar|^availab/.test(h)) { n.tab = 'reserve'; n.step = 1; }
  else n.tab = { studio: 'studio', rest: 'rest', reviews: 'reviews', discover: 'nearby' }[h] || 'home';
  this.routing = true; this.setState(n); this.routing = false;
  if (first) history.replaceState(null, '', (this.hash() ? '#' + this.hash() : location.pathname + location.search));
}
fresh() { return { ci: '', co: '', step: 1, hold: null, posted: null, done: null, rec: null, back: false, dep: 0, q1: null, err: {}, note: '' }; }
after() {
  this.fit(); this.warm();
  const s = this.state, k = s.tab + s.step + (s.rec ? 'r' : '') + s.q;
  if (this.was !== undefined && this.was !== k && (s.tab === 'reserve' || s.q)) { const h = document.querySelector(s.q ? '.qs h2' : '.card h2'); if (h) { h.tabIndex = -1; h.focus({ preventScroll: true }); } const c = document.querySelector('.card'); if (c) c.scrollTop = 0; }
  if (this.wasT !== undefined && this.wasT !== s.tab && !this.knows) this.nudge();
  const came = this.wasT !== undefined && this.wasT !== s.tab && s.tab === 'reserve';
  this.wasT = s.tab; this.was = k; if (came && s.cal === 'fail') this.loadCal();
  if (s.tab === 'reserve' && s.step >= 2 && !this.qrs) this.qrs = ['gcash', 'unionbank'].map((n) => { const i = new Image(); i.src = 'assets/images/qr-' + n + '.png'; return i; });
}
/* ---------- open dates and price ---------- */
/* three tries; until the calendar is in, no day can be picked */
async loadCal() {
  if (this.calOn) return; this.calOn = true; if (this.state.cal === 'fail') this.setState({ cal: 'slow' });
  const late = setTimeout(() => { if (!this.state.cal) this.setState({ cal: 'slow' }); }, 1500);
  let b = null; for (const w of [0, 1500, 4000]) { if (w) await new Promise((go) => setTimeout(go, w)); b = await api.blocked().catch(() => null); if (b) break; }
  clearTimeout(late); this.calOn = false; if (!b) { this.setState({ cal: 'fail' }); return; }
  this.setState({ blocked: b, cal: 'ok' }); const s = this.state; if (!s.ci) this.openMonth(); if (s.ci && s.co && !this.done1() && !this.mine() && !this.free(s.ci, s.co)) this.taken();
}
/* today's weather in General Santos, from our own weather service; without it the greeting goes by the clock */
async weather() {
  const c = store('sessionStorage', 'cascade.wx.v2'); if (c && Date.now() - c.t < 9e5) return this.setState({ wx: c });
  const late = setTimeout(() => { if (!this.state.wx) this.setState({ wx: { k: '' } }); }, 1500);
  let w = { k: '' };
  try {
    const n = ((await call(SB + '/functions/v1/weather-proxy', { headers: { apikey: ANON, Authorization: 'Bearer ' + ANON } }, 6000)) || {}).current || {}, code = Number(n.code ?? NaN), d = String(n.description || '');
    const wet = Number.isNaN(code) ? /rain|shower|drizzle|storm/i.test(d) : (code >= 51 && code <= 67) || (code >= 80 && code <= 82) || code >= 95, grey = Number.isNaN(code) ? /cloud|overcast/i.test(d) : code === 3;
    w = { k: wet ? 'rain' : Number(n.temp) >= 32 ? 'hot' : grey ? 'grey' : 'fair' }; store('sessionStorage', 'cascade.wx.v2', { ...w, t: Date.now() });
  } catch (e) { /* the clock is enough */ }
  clearTimeout(late); this.setState({ wx: w });
}
/* the Airbnb rating (kept in the database) and the lowest nightly rate (from the rate card); without an answer the page shows RATING and no price */
async facts() {
  const H = { headers: { apikey: ANON, Authorization: 'Bearer ' + ANON } };
  call(SB + '/rest/v1/app_settings?select=value&key=eq.airbnb_rating', H).then((d) => { let v = d && d[0] && d[0].value; if (typeof v === 'string') v = JSON.parse(v); if (v && v.score >= 1 && v.score <= 5 && Number.isInteger(v.count) && v.count > 0) this.setState({ rating: { score: v.score, count: v.count } }); }).catch(() => {});
  /* the Airbnb price the owner last saw, typed in the Staff app (Pricing, Rates and fees); without it the one typed above stays */
  call(SB + '/rest/v1/app_settings?select=value&key=eq.airbnb_price', H).then((d) => { let v = d && d[0] && d[0].value; if (typeof v === 'string') v = JSON.parse(v); if (v && v.night >= 500 && v.night < 100000 && /^\d{4}-\d{2}-\d{2}$/.test(v.seen) && v.seen >= AIRBNB.seen) { AIRBNB.night = Number(v.night); AIRBNB.seen = v.seen; this.setState({}); } }).catch(() => {});
  call(SB + '/functions/v1/rate-card', H).then((d) => { const b = d && d.card && Number(d.card.base); if (b > 0) this.setState({ base: b }); }).catch(() => {});
}
done1() { const s = this.state; return !!(s.done || this.holdLive()); }
isBooked(d) { return this.state.blocked.some((e) => d >= e[0] && d < e[1]); }
free(a, b) { for (let d = a; d < b; d = addDays(d, 1)) if (this.isBooked(d)) return false; return true; }
openMonth() { const t = today(), v = this.state.view; if (v !== t.slice(0, 7)) return; let n = 0; for (let d = t; d.slice(0, 7) === v; d = addDays(d, 1)) if (!this.isBooked(d)) n++; if (n < 5) this.setState({ view: this.shift(v, 1), moved: v }); }
shift(v, k) { const m = +v.slice(0, 4) * 12 + +v.slice(5) - 1 + k; return Math.floor(m / 12) + '-' + pad(m % 12 + 1); }
month(k) { const v = this.shift(this.state.view, k), a = today().slice(0, 7); if (v >= a && v <= this.shift(a, 12)) this.setState({ view: v }); }
async quote() {
  const { ci, co } = this.state; if (!ci || !co || span(ci, co) > 60) return; const key = ci + '|' + co;
  if (this.state.q1 && this.state.q1.key === key) return;
  this.setState({ qErr: 0 });
  for (let i = 0; i < 3; i++) {
    try { const j = await api.quote(ci, co); if (this.state.ci + '|' + this.state.co !== key) return; if (!j.quote) throw new Error('no quote'); if (j.security_deposit > 0) RULE.deposit = j.security_deposit; this.setState({ q1: { key, total: j.quote.total, each: j.quote.tier_rate, pct: j.quote.tier_pct, promo: j.quote.promo_nights || 0, auto: j.quote.auto_nights || 0, offers: j.offers || [], tiers: (j.card && j.card.tiers) || [], long: j.long_stay } }); return; }
    catch (e) { await new Promise((ok) => setTimeout(ok, 700 * (i + 1))); }
  }
  if (this.state.ci + '|' + this.state.co === key) this.setState({ qErr: 1 });
}
/* ---------- the booking ---------- */
valid(s) {
  const e = {}; if (s.name.trim().length < 2) e.name = 'Please add your full name.';
  if (!/^\d{6,}$/.test(this.phoneFull().slice(s.cc.length).replace(/[\s\-()]/g, ''))) e.phone = s.phone.trim() ? 'Please check the number.' : 'Please add your mobile number.';
  if (s.email.trim() && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s.email.trim())) e.email = 'Please check this email, or leave it empty.';
  return { ok: !Object.keys(e).length, e };
}
/* a Philippine number may be typed as 0917..., 917..., 63917... or 0063917... */
phoneFull() { const s = this.state, p = s.phone.trim(); if (s.cc !== '+63') return s.cc + ' ' + p; const m = p.replace(/\D/g, '').match(/^(?:00)?630?(9\d{9})$/); return '+63 ' + (m ? m[1] : p.replace(/^0+/, '')); }
key() { const s = this.state; return s.ci + '|' + s.co; }
/* the hold's end in Manila time, e.g. Sat Dec 26, 3:50 PM */ holdAt() { const u = new Date(Date.parse(this.state.hold.until) + 288e5), d = u.toISOString().slice(0, 10), h = u.getUTCHours(); return wd(d) + ' ' + fmt(d) + ', ' + (h % 12 || 12) + ':' + pad(u.getUTCMinutes()) + '\u00a0' + (h < 12 ? 'AM' : 'PM'); } holdLive() { const h = this.state.hold; return !!(h && h.key === this.key() && h.until && new Date(h.until) > new Date()); }
asked() { const s = this.state; return [s.hold, s.posted].find((b) => b && b.key === this.key()); } /* the guest's own earlier request for these dates */
mine() { const b = this.asked(); return !!b && (!b.until || Date.now() - new Date(b.until) < 4e6); } /* it may still show as booked: an ended hold is cleared from the calendar once an hour */
mates() { const s = this.state; return s.mates.slice(0, s.guests - 1).map((x) => x.trim()).filter(Boolean); }
/* what the host was told. When any of it changes, the request is sent again */
sig() { const s = this.state; return JSON.stringify([s.name.trim(), this.phoneFull(), s.email.trim(), s.guests, this.mates(), s.req.trim(), s.pay, this.money().withDep]); }
told(b) { return !b.sig || b.sig === this.sig(); }
payload() {
  const s = this.state, q = s.q1, mates = this.mates(), m = this.money();
  const notes = [s.req.trim() ? 'Please prepare: ' + s.req.trim().replace(/[.\s]+$/, '') : '', mates.length ? 'With: ' + mates.join(', ') : '', 'Paying by ' + (s.pay === 'b' ? 'bank transfer' : 'GCash'), m.withDep ? peso(RULE.deposit) + ' refundable deposit sent together' : ''].filter(Boolean).join('. ');
  return { guest_name: s.name.trim(), guest_phone: this.phoneFull(), guest_email: s.email.trim() || undefined, checkin_date: s.ci, checkout_date: s.co, pax: s.guests, notes, companions: mates, deposit_included: m.withDep || undefined, replace_token: (s.posted || s.hold || {}).token || undefined, total_amount: q.total, deposit_amount: q.total, pay_full: true, contact_type: 'phone' };
}
money() { const s = this.state, away = s.ci ? span(today(), s.ci) : 99, must = away < 2, withDep = must || s.dep === 1; return { away, must, withDep, due: (s.q1 ? s.q1.total : 0) + (withDep ? RULE.deposit : 0) }; }
/* the dates went to someone else. A guest who may have paid hears what to do about the money, and a chosen receipt stays */
taken() {
  const s = this.state;
  if (s.rec) this.setState({ busy: '', note: PAID_TAKEN }); else this.setState({ ...this.fresh(), busy: '', note: s.step === 4 || s.back || this.asked() ? PAID_TAKEN : TAKEN });
}
gone(e) {
  if (/dates_unavailable/.test(e.message)) { this.taken(); this.loadCal(); return true; }
  return false;
}
/* sends the request; the server lets go of the one it replaces */
async request(hold) {
  const s = this.state, b = { key: this.key(), sig: this.sig(), dep: s.dep }, more = { ci: s.ci, co: s.co, q1: s.q1 }; WHO.forEach((k) => { more[k] = s[k]; });
  const d = await api.book({ ...this.payload(), ...(hold ? { hold: true } : {}) });
  Object.assign(b, { until: d.hold !== false && d.hold_expires_at ? d.hold_expires_at : '', id: d.inquiry_id, ref: d.ref, token: d.receipt_upload_token, url: d.status_url });
  store('localStorage', HOLD, b.until ? { ...b, ...more } : null);
  this.setState({ hold: b.until ? b : null, posted: b.until || !b.token ? null : b });
  return b;
}
async pay() {
  const s = this.state; if (s.busy || !s.q1) return; const m = this.money(), live = this.holdLive(), v = this.valid(s);
  if (!v.ok) { this.setState({ step: 2, err: v.e, note: '' }); return; }
  if (m.away < RULE.holdDays || (live && this.told(s.hold))) { /* close dates: nothing is sent until the guest has paid */
    if (!live && !this.mine()) { /* so the calendar is read once more before the code shows */
      this.setState({ busy: 'pay', note: '' }); const b = await api.blocked().catch(() => null);
      if (!b) { this.setState({ busy: '', note: 'We could not check your dates just now. Nothing was charged. Please tap again.' }); return; }
      this.setState({ blocked: b, cal: 'ok' }); if (!this.free(s.ci, s.co)) { this.taken(); return; }
    }
    this.setState({ busy: '', step: 4, note: '' }); return;
  }
  this.setState({ busy: 'pay', note: '' }); track('reservation_submit');
  try { await this.request(true); this.setState({ busy: '', step: 4 }); }
  catch (e) {
    if (live && /dates_unavailable/.test(e.message)) this.setState({ busy: '', step: 4, note: 'Your dates are still held for you, but we could not change your details just now. Please send us the change on Messenger.' });
    else if (!this.gone(e)) this.setState({ busy: '', note: e.network ? 'The connection dropped. Nothing was charged. Please tap again.' : 'That did not go through. Please try again, or message us.' });
  }
}
pick(f) {
  if (!f) return;
  const t = f.type || '', why = /hei[cf]/i.test(t || f.name) ? HEIC : !/^(image\/(jpeg|png|webp)|application\/pdf)$/.test(t) ? TYPE : f.size > (/pdf/.test(t) ? MB10 : 25e6) ? BIG : '';
  if (why) { this.setState({ note: why }); return; }
  if (this.state.rec && this.state.rec.url) URL.revokeObjectURL(this.state.rec.url);
  this.setState({ rec: { f, name: f.name || 'receipt.jpg', url: /^image/.test(f.type) ? URL.createObjectURL(f) : '' }, note: '' });
}
async send() {
  const s = this.state; if (s.busy || !s.rec) return; const live = this.holdLive(), v = this.valid(s);
  if (!v.ok) { this.setState({ step: 2, err: v.e, note: '' }); return; }
  this.setState({ busy: 'send', note: '' });
  try {
    const f = await shrink(s.rec.f); if (f.size > MB10) throw new Error('file_too_large');
    let b = live ? s.hold : s.posted && s.posted.key === this.key() ? s.posted : null;
    if (!b || !this.told(b)) {
      if (!b) track('reservation_submit');
      try { b = await this.request(live); } catch (e) { if (!b || e.network) throw e; } /* a change that is refused: the first request still stands, and the receipt goes there */
    }
    let up = true; if (b.token) await api.receipt(f, s.rec.name, b.token); else up = false;
    track('reservation_success'); store('localStorage', HOLD, null);
    this.setState({ busy: '', step: 5, big: false, rec: null, back: false, done: { ref: b.ref || '', url: b.url || '', up, due: this.money().due, withDep: this.money().withDep } });
  } catch (e) {
    if (this.gone(e)) return; if (/booking_closed/.test(e.message)) store('localStorage', HOLD, null);
    this.setState({ busy: '', note: e.network ? 'The connection dropped. Your receipt is still here. Please tap again.' : /booking_closed/.test(e.message) ? CLOSED : /file_too_large/.test(e.message) ? BIG : /file_type|content_mismatch/.test(e.message) ? TYPE : 'Your receipt did not go through. Please tap again, or send it to us on Messenger.' });
  }
}
async saveQr() {
  const u = 'assets/images/' + (this.state.pay === 'b' ? 'qr-unionbank' : 'qr-gcash') + '.png', name = 'cascade-' + (this.state.pay === 'b' ? 'unionbank' : 'gcash') + '-qr.png';
  try { if (matchMedia('(pointer:coarse)').matches && navigator.canShare) { const f = new File([await (await fetch(u)).blob()], name, { type: 'image/png' }); if (navigator.canShare({ files: [f] })) { await navigator.share({ files: [f] }); return; } } }
  catch (e) { if (e.name === 'AbortError') return; }
  const a = document.createElement('a'); a.href = u; a.download = name; document.body.appendChild(a); a.click(); a.remove();
}
copy(v, k) { const ok = () => { this.setState({ copied: k }); clearTimeout(this.tc); this.tc = setTimeout(() => this.setState({ copied: '' }), 1600); }; try { navigator.clipboard.writeText(v).then(ok, () => {}); } catch (e) { /* no clipboard: the number stays readable */ } }

renderVals() {
const s = { ...this.state };
const TABS = ['home', 'studio', 'rest', 'reviews', 'nearby', 'reserve'];
const NAMES = { studio: 'Studio', rest: 'Rest', reviews: 'Reviews', nearby: 'Discover', reserve: 'See open dates' };
const B = 'assets/images/site/', X = '.webp';
const SHOTS = [
['studio-evening', 'The whole studio in the evening: bed, sofa, art and the kitchen beyond', '50% 50%', 'Space to simply be', 'studio-evening-m'],
['studio-day', 'The studio by day, kitchen, sofa and bed in one bright room', '50% 50%', 'Mornings, unhurried', 'studio-day-m'],
['kitchen', 'White kitchen with marble counter and three pendant lamps', '50% 50%', 'Slow coffee, your way', 'kitchen-m'],
['sofa', 'Sofa, coffee table with books, and a lit lamp', '50% 50%', 'One more chapter', 'sofa-m'],
['towels', 'Rolled white towels under a rain shower', '50% 50%', 'Warm rain, soft towels', 'towels-m'],
['porch', 'Small porch with a wooden table and two chairs', '50% 50%', 'Evenings on the porch', 'porch-m']
];
const sh = SHOTS[s.shot];
const PLACES = [
/* id, alt, position, name, feeling, how far */
['soluna', 'A table outside at Soluna at dusk, the bar glowing behind it', '58% 50%', 'Soluna', 'Dinner under open sky', 'About 12 min by Grab'],
['edsai', 'White arches and marble tables at Edsai Café', '50% 50%', 'Edsai Café', 'Matcha and soft light', 'About 15 min by Grab'],
['valley-high', 'Tables outside under the trees at Valley High', '40% 50%', 'Valley High', 'Supper in the open air', 'About 12 min by Grab'],
['seven-monkeys', 'Glowing shelves behind the bar at 7 Monkeys', '55% 50%', '7 Monkeys', 'A quiet nightcap', 'Tuesday to Saturday, from 7 PM'],
['queen-tuna', 'Orange lifeguard tower on the beach at Queen Tuna Park', '56% 50%', 'Queen Tuna Park', 'Bare feet, city sand', 'Photo by Michael E. Peligro, CC BY-SA 4.0, adapted'],
['gumasa', 'Palm trees and pale sand at Gumasa Beach', '40% 50%', 'Gumasa Beach', 'White sand, calm water', 'About 1 hour by van, then a tricycle'],
['safi', 'A paraglider over green hills and the sea', '50% 50%', 'Safi Ranch', 'Fly over the coast', 'Maasim, Sarangani'],
['sarangani-bay', 'The General Santos coastline from above', '64% 50%', 'Sarangani Bay', 'The bay, from above', 'Right on the city’s edge'],
['sg-farm', 'Painted cabins glowing below a mountain at dusk', '60% 50%', 'SG Farm', 'Orchards and cool air', 'About 45 min by Grab'],
['euphoria', 'Sunset over the ridge at Euphoria Flower Farm', '78% 50%', 'Euphoria Flower Farm', 'Sunset on the ridge', 'About 1 hour, in Tupi'],
['lake-sebu', 'Wooden boats among pink lotus on Lake Sebu', '30% 50%', 'Lake Sebu', 'Lotus, boats and mist', 'About 2 hours by bus'],
['sanchez-peak', 'A tent on Sanchez Peak above the city lights', '52% 50%', 'Sanchez Peak', 'First light, highest point', 'A sunrise hike in GenSan']
];
const SHADE = [[0.33, 0.51, 0.5, 0.55], [0.55, 0.71, 0.56, 0.58], [0.33, 0.53, 0.5, 0.55], [0.43, 0.55, 0.5, 0.55], [0.27, 0.47, 0.5, 0.56], [0.0, 0.0, 0.64, 0.64], [0.53, 0.65, 0.56, 0.55], [0.39, 0.57, 0.5, 0.55], [0.29, 0.02, 0.54, 0.6], [0.13, 0.45, 0.5, 0.55], [0.55, 0.69, 0.62, 0.62], [0.0, 0.0, 0.5, 0.55]]; /* measured per photo: title desktop, title phone, name desktop, name phone */
const pl = PLACES[s.place], sh4 = SHADE[s.place], tA = [.52, .72, .62, .72, .74, .74, .62, .7, .5, .78, .74, .5][s.place], tB = Math.min(.8, sh4[1] + .06).toFixed(2);
const RES = { 1: ['lamps', 'The studio in the evening, bed made and lamps on', '50% 50%', '', 'lamps-m'], 2: ['mugs', 'Four white mugs lined up on the kitchen shelf', '50% 50%', '', 'mugs-m'], 3: ['sofa', 'Sofa, coffee table with books, and a lit lamp', '50% 50%', '', 'sofa-m'], 4: ['sofa', 'Sofa, coffee table with books, and a lit lamp', '50% 50%', '', 'sofa-m'], 5: ['bedside', 'A lamp left on beside the bed', '50% 50%', '', 'bedside-m'] };
const SUN = ['coffee', 'A mug of coffee, still steaming, on soft linens in the morning light', '50% 50%', '', 'coffee-m'], HOME = ['night', 'The studio at night from the kitchen counter, pendant lamps lit and the bed made', '50% 50%', '', 'night-m'], REST = ['rest', 'The bed beneath a glowing lamp, dark curtains drawn', '50% 50%', '', 'rest-m'], LINEN = ['linen', 'Pressed white linens and a row of soft pillows', '50% 50%', '', 'linen-m'];
const L = 'x:64px;', DK = '38,28,24', LT = '250,244,235';
/* where the words sit on each photo: d = desktop, m = phone */
const at = (o) => { const c = (k) => k === 'ink' ? '#2B211C' : '#F8F2E8'; return `--x:${o.x ?? 'auto'};--r:${o.r ?? 'auto'};--y:${o.y ?? 'auto'};--b:${o.b ?? 'auto'};--w:${o.w ?? '640px'};--al:${o.al ?? 'left'};--fs:${o.fs};--c:${c(o.c)};--my:${o.my ?? 'auto'};--mb:${o.mb ?? 'auto'};--mfs:${o.mfs};--mc:${c(o.mc)}`; };
const size = (t) => { const n = Math.max(...t.split('\n').map((x) => x.length)); return n < 13 ? ['clamp(68px,8.4cqi,140px)', '17cqi'] : n < 22 ? ['clamp(58px,6.6cqi,110px)', '13.4cqi'] : n < 40 ? ['clamp(46px,4.9cqi,80px)', '11.4cqi'] : ['clamp(36px,3.4cqi,56px)', '9.2cqi']; };
const STORY = [
{ p: SHOTS[5], g: 'You arrive.', t: '“Check-in was\na breeze.”', u: 'A guest from Illinois, October 2025', pl: { x: '40%', b: '17%', mb: '146px' }, v: 'bc', mv: 'b' },
{ p: SHOTS[4], g: 'You look around.', t: '“…the tidiest place\nwe’ve stayed.”', u: 'Shasha, November 2026', pl: { r: '64px', b: '17%', al: 'right', w: '720px', mb: '146px' }, v: 'br', mv: 'b' },
{ p: RES[5], g: 'You stay in.', t: '“It was so cozy, comfortable, and relaxing that we didn’t even bother going out…”', u: 'Sandra Nicole, November 2026', pl: { x: '64px', y: '17%', w: '34%', my: '116px' }, v: 'l', mv: 't' },
{ p: RES[2], g: 'You notice the little things.', t: '“…there’s free coffee and chocolate.”', u: 'Bianca, November 2026', pl: { x: '64px', b: '13%', w: '1240px', c: 'ink', mb: '236px', mc: 'ink' }, v: 'ink', mv: 'ink' },
{ p: LINEN, g: 'You wake up slowly.', t: '“…it was beyond hotel quality.”', u: 'Carissa, July 2026', pl: { x: '64px', b: '14%', w: '900px', c: 'ink', mb: '146px', mc: 'ink' }, v: 'ink', mv: 'ink' },
{ p: HOME, g: 'And you come back.', t: '“Our home away from home in Gensan.”', u: 'A returning guest, November 2026', pl: { x: '64px', y: '17%', w: '46%', mb: '146px' }, v: 'l', mv: 'b' }
];
const st0 = STORY[s.story];
const TOP = `linear-gradient(to bottom, rgba(${DK},.46), rgba(${DK},0) 19%)`;
const VD = { l: `radial-gradient(52% 22% at 22% 100%, rgba(${DK},.8), rgba(${DK},.6) 50%, rgba(${DK},0)), linear-gradient(to right, rgba(${DK},.74), rgba(${DK},.52) 32%, rgba(${DK},0) 58%)`, r: `linear-gradient(to left, rgba(${DK},.72), rgba(${DK},.5) 34%, rgba(${DK},0) 60%)`, rs: `radial-gradient(60% 46% at 82% 40%, rgba(${DK},.66), rgba(${DK},0))`, br: `radial-gradient(80% 80% at 92% 88%, rgba(${DK},.8), rgba(${DK},.5) 45%, rgba(${DK},0))`, ink: `linear-gradient(to top, rgba(${LT},.86), rgba(${LT},.7) 30%, rgba(${LT},0) 52%)`, off: 'linear-gradient(transparent,transparent)', sun: `radial-gradient(48% 48% at 50% 38%, rgba(${DK},.54), rgba(${DK},.34) 60%, rgba(${DK},0))`, bc: `radial-gradient(56% 62% at 56% 92%, rgba(${DK},.84), rgba(${DK},.66) 48%, rgba(${DK},0))`, bl: `radial-gradient(70% 78% at 6% 100%, rgba(${DK},.82), rgba(${DK},.5) 46%, rgba(${DK},0))`, dim: `linear-gradient(rgba(${DK},.42),rgba(${DK},.42))` };
const COR = s.tab === 'reserve' ? 'linear-gradient(transparent,transparent)' : `radial-gradient(62% 52% at 104% 108%, rgba(${DK},.93), rgba(${DK},.82) 34%, rgba(${DK},.52) 56%, rgba(${DK},.2) 78%, rgba(${DK},0))`, BOT = `${COR}, linear-gradient(to top, rgba(${DK},.4), rgba(${DK},0) 18%)`, TOPM = `linear-gradient(to bottom, rgba(${DK},.74), rgba(${DK},.56) 7%, rgba(${DK},.2) 13%, rgba(${DK},0) 19%)`;
const VM = { sun: `radial-gradient(90% 32% at 50% 30%, rgba(${DK},.52), rgba(${DK},.32) 55%, rgba(${DK},0)), ${TOPM}, linear-gradient(to top, rgba(${DK},.4), rgba(${DK},0) 20%)`, bs: `linear-gradient(to top, rgba(${DK},.86), rgba(${DK},.74) 28%, rgba(${DK},.42) 44%, rgba(${DK},0) 64%), ${TOPM}`, t: `linear-gradient(to bottom, rgba(${DK},.78), rgba(${DK},.58) 36%, rgba(${DK},0) 62%), linear-gradient(to top, rgba(${DK},.62), rgba(${DK},0) 24%)`, b: `linear-gradient(to top, rgba(${DK},.86), rgba(${DK},.66) 40%, rgba(${DK},0) 66%), ${TOPM}`, ink: `linear-gradient(to top, rgba(${LT},.92), rgba(${LT},.78) 40%, rgba(${LT},0) 60%), ${TOPM}`, off: `linear-gradient(to top, rgba(${DK},.62), rgba(${DK},.42) 20%, rgba(${DK},0) 36%), ${TOPM}` };
const veilOf = (d, m) => `position:absolute;inset:0;pointer-events:none;--vd:${TOP}, ${VD[d]}${d === 'ink' ? '' : ', ' + BOT};--vm:${VM[m]}`;
const hr = new Date(Date.now() + 288e5).getUTCHours(); /* clock in General Santos */
const hi = helloNow(new Date(Date.now() + 288e5), s.wx); this.said = hi.t;
const WORDS = {
studio: { g: 'Tuloy po kayo.', lang: 'tl', t: 'A beautiful space,\nall to yourself.', u: '', pl: { r: '64px', y: '25%', al: 'right', w: '640px', my: '92px', mfs: '12.8cqi' }, v: 'rs', mv: 't', fs: 'clamp(52px,5.4cqi,90px)' },
rest: { g: '', lang: 'en', t: 'slow\nmorning\nrituals', u: 'Dark curtains, cool air, and linens pressed for you.', pl: { x: '64px', y: '15%', my: '92px' }, v: 'l', mv: 't' },
reviews: { ...st0, lang: 'en' } };
const W = WORDS[s.tab], [f1, f2] = W ? size(W.t) : ['', ''];
const HL = W ? { g: W.g, lang: W.lang, t: W.t, u: W.u, st: at({ fs: W.fs ?? f1, mfs: f2, ...W.pl }) } : { g: '', lang: 'en', t: '', u: '', st: '' };
const showT = !!W && !s.zoom && !(s.tab === 'studio' && s.shot > 0);
const flip = (TABS.indexOf(s.tab) * 7 + s.story) % 2 === 0;
/* two slots per tab, so one photo melts into the next */
const narrow = matchMedia(NARROW).matches, SETS = { home: [[SUN], 0], studio: [SHOTS, s.shot], rest: [[REST], 0], reviews: [STORY.map((x) => x.p), s.story], nearby: [PLACES.map((x) => [...x.slice(0, 4), narrow ? x[0] + '-m' : x[0]]), s.place], reserve: [[1, 2, 3, 4, 5].map((k) => RES[k]), Math.min(5, s.step) - 1] };
const photos = TABS.flatMap((t) => { const [list, i] = SETS[t], at = this.at[t] ||= { open: 0, 0: i, 1: i }; if (at[at.open] !== i) { at.open ^= 1; at[at.open] = i; } /* two frames take turns: the one that leaves keeps its photo while it fades */ return [0, 1].flatMap((slot) => { const x = list[at[slot]], on = at.open === slot && t === s.tab; return [[0, 'ph desk'], [4, 'ph fone']].flatMap(([k, cls]) => {
  const src = B + x[k] + X, full = this.pic(src, on, this.phone === (k === 4)), soft = this.soft[src], look = (o) => 'object-position:' + x[2] + ';opacity:' + (o ? 1 : 0); cls += on ? ' on' : '';
  return [{ cls: cls + ' lq', src: soft ? 'data:image/webp;base64,' + (TINY[x[k]] || TINY[x[0]]) : null, alt: '', hide: 'true', style: look(on && soft) }, { cls, src: full, alt: on ? x[1] : '', hide: on ? 'false' : 'true', style: look(on && full) }];
}); }); });
const go = {}, is = {}, cur = {}; this.cnt = [SHOTS.length, STORY.length, PLACES.length];
const url = (t, i) => B + SETS[t][0][i][this.phone ? 4 : 0] + X;
this.near = [1, -1].map((d) => this.step(d)).filter(Boolean).map((n) => url(n.tab, n.i)); if (s.tab === 'reserve') this.near.unshift(url('reserve', Math.min(4, s.step))); this.warms = TABS.map((t) => url(t, 0));
TABS.forEach((t) => { go[t] = () => this.setState({ tab: t, q: false, zoom: false, big: false, shot: 0, story: 0, place: 0, ...(t === 'reserve' && s.done ? this.fresh() : {}) }); is[t] = s.tab === t; cur[t] = s.tab === t ? 'page' : 'false'; });
const nt = TABS[Math.min(5, TABS.indexOf(s.tab) + 1)];
const calIn = s.cal === 'ok', noCal = s.cal === 'fail', booked = (d) => this.isBooked(d), free = (a, b) => this.free(a, b), t0 = today();
const picking = !!s.ci && !s.co, ready = !!s.ci && !!s.co, m0 = s.view + '-01', len = new Date(Date.UTC(+s.view.slice(0, 4), +s.view.slice(5), 0)).getUTCDate(), lead = (utc(m0).getUTCDay() + 6) % 7, name = MON_L[+s.view.slice(5) - 1] + ' ' + s.view.slice(0, 4);
const days = [];
for (let i = 0; i < lead; i++) days.push({ n: '', off: true, on: false, label: 'Empty', pick: null, style: 'visibility:hidden;border:0;height:40px' });
for (let k = 1; k <= len; k++) {
const i = s.view + '-' + pad(k), past = i < t0, asOut = picking && i > s.ci && free(s.ci, i), off = past || !calIn || (booked(i) && !asOut), end = i === s.ci || i === s.co, mid = ready && i > s.ci && i < s.co;
let x = 'height:40px;border:0;padding:0;font-size:17px;font-variant-numeric:tabular-nums;';
if (end) x += 'background:#2E211C;color:#F8F2E8;border-radius:' + (!ready ? '20px' : i === s.ci ? '20px 0 0 20px' : '0 20px 20px 0') + ';';
else if (mid) x += 'background:rgba(214,184,143,.55);';
else if (off) x += 'background:none;color:#6B5B50;' + (past || !calIn ? 'opacity:.55;' : 'color:rgba(107,91,80,.5);text-decoration:line-through rgba(43,33,28,.75);');
else x += 'background:none;border-radius:20px;';
days.push({ n: k, off, on: end || mid, style: x, label: fmt(i) + (past ? ', past' : !calIn ? ', not loaded yet' : off ? ', booked' : ', available'), pick: () => {
if (asOut) { this.setState({ co: i, note: '' }); this.quote(); track('date_range_selected'); } else if (!booked(i)) this.setState({ ci: i, co: '', q1: null, note: picking && i > s.ci ? 'A night in between is booked, so we started from this day.' : '' }); } });
}
const Q1 = ready && s.q1 && s.q1.key === s.ci + '|' + s.co ? s.q1 : null, n = ready ? span(s.ci, s.co) : 0, total = Q1 ? Q1.total : 0, pct = Q1 ? Q1.pct : 0, nights = n + (n === 1 ? ' night' : ' nights');
const T = Q1 ? Q1.tiers.map((x) => [Number(x.min_nights), Number(x.pct)]) : [], D = RULE.deposit;
const bank = s.pay === 'b', each = Q1 ? Q1.each : 0, long = n >= RULE.longNights, { away, must: depMust, withDep } = this.money(), due = total + (withDep ? D : 0);
const live = span(AIRBNB.seen, t0) <= AIRBNB.days && Q1 && !Q1.promo && n < 14, bnb = n >= 7 ? Math.round(AIRBNB.night * AIRBNB.weekFactor) * n : AIRBNB.night * n, sv = live ? Math.floor((bnb - total) / 10) * 10 : 0;
const up = Q1 && T.find((x) => x[0] > n && x[0] - n <= 2 && x[0] < RULE.longNights && free(s.co, addDays(s.co, x[0] - n)));
const v5 = this.valid(s), E = s.err, held = this.holdLive(), dn = s.done || {}, noteP = s.step === 1 && s.note === PAID_TAKEN;
const sum = 'Hi Cascade Hideaway, ' + (s.note === PAID_TAKEN || s.note === CLOSED ? 'I have paid for my stay' + (ready ? ' from ' + fmt(s.ci) + ' to ' + fmt(s.co) : '') + ', but the request could not go through. Here is my receipt.' : ready ? 'I’d love to stay from ' + fmt(s.ci) + ' to ' + fmt(s.co) + ' for ' + s.guests + (s.guests === 1 ? ' guest' : ' guests') + '.' : 'I have a question about staying with you.');
return {
greet: hi.t.split(/(?<=[.?]) /)[0], greet2: hi.t.split(/(?<=[.?]) /).slice(1).join(' '), gIc: ICON[hi.i], gC: s.wx ? 'g on' : 'g', fxR: hi.f === 'rain', fxL: hi.f === 'lights', photos, go, is, cur, P: { n: pl[3], t: pl[4], d: pl[5] }, plA: s.place % 2 === 0, plB: s.place % 2 === 1, cats: ['Eat', 'Sea', 'Hills'].map((t, k) => ({ t, on: Math.floor(s.place / 4) === k, pick: () => this.setState({ place: k * 4 }) })), dthumbs: [0, 1, 2, 3].map((n) => { const k = Math.floor(s.place / 4) * 4 + n; return { label: PLACES[k][3], on: k === s.place, pick: () => { if (k !== s.place) this.setState({ place: k }); }, style: 'background-image:url(' + B + 't/' + PLACES[k][0] + X + ')' }; }), caption: sh[3],
stage: s.zoom ? 'stage zoom' : 'stage', look: s.zoom ? 'look in' : s.tab === 'studio' ? 'look' : 'look no',  zoomed: s.zoom, zoomLabel: s.zoom ? 'Zoom out' : 'Zoom in and look around', plus: s.zoom ? 'M6.5 9.5h6' : 'M6.5 9.5h6M9.5 6.5v6', zoom: () => this.setState({ zoom: !s.zoom }),
thumbs: SHOTS.map((x, k) => ({ label: x[3], on: k === s.shot, pick: () => this.setState({ shot: k }), style: 'background-image:url(' + B + 't/' + x[4] + X + ')' })),
move: (e) => { const el = e.currentTarget, b = el.getBoundingClientRect(); el.style.setProperty('--mx', (((e.clientX - b.left) / b.width) * 2 - 1).toFixed(3)); el.style.setProperty('--my', (((e.clientY - b.top) / b.height) * 2 - 1).toFixed(3)); },
down: (e) => { this.x0 = [e.clientX, e.clientY]; }, upp: (e) => { const a = this.x0; this.x0 = null; if (!a || Math.hypot(e.clientX - a[0], e.clientY - a[1]) > 10 || Date.now() - (this.swiped || 0) < 350) return; /* a tap */ if (s.tab === 'studio') this.setState({ zoom: !s.zoom }); else if (s.tab === 'reviews') this.flow(1); },
hintOn: !!s.hint, hintT: 'Swipe to see more',
qImg: s.q || this.qSeen ? (this.qSeen = 'assets/images/site/coffee-m.webp') : null, openD: () => { track('questions_to_dates'); go.reserve(); }, askQ: () => track('questions_to_messenger'),
ask1: !!s.ask, askY: () => this.choose(1), askN: () => this.choose(0),
segs: STORY.map((x, k) => ({ cls: 'seg' + (k < s.story ? ' dn' : ''), on: k === s.story, label: x.g + ' ' + x.u, pick: () => this.setState({ story: k }) })), prevS: () => this.setState({ story: Math.max(0, s.story - 1) }), nextS: () => this.flow(1),
pager: s.tab === 'studio' || s.tab === 'rest' ? [...SHOTS.map((x, k) => ({ label: x[3], on: s.tab === 'studio' && k === s.shot, pick: () => this.setState({ tab: 'studio', shot: k }) })), { label: 'Rest', on: s.tab === 'rest', pick: () => this.setState({ tab: 'rest' }) }] : s.tab === 'reviews' ? STORY.map((x, k) => ({ label: x.g + ' ' + x.u, on: k === s.story, pick: () => this.setState({ story: k }) })) : [0, 1, 2, 3].map((n) => { const k = Math.floor(s.place / 4) * 4 + n; return { label: PLACES[k][3], on: k === s.place, pick: () => this.setState({ place: k }) }; }),
rateT: ((x) => Number(x.score).toFixed(2) + ' from ' + x.count + ' Airbnb reviews')(s.rating || RATING), fromT: s.base ? 'From ₱' + Number(s.base).toLocaleString('en-PH') + ' a night. Longer stays cost less.' : '',
barsC: W && W.mv === 'ink' ? 'bars fone dk' : 'bars fone', inkL: W && W.v === 'ink' ? 'ink' : '', curS: s.tab === 'studio' || s.tab === 'rest' ? 'page' : 'false',
q: s.q, qB: s.q ? 'qsb on' : 'qsb', qC: s.q ? 'panel qs on' : 'panel qs', qShut: !s.q, help: () => this.setState({ q: !s.q }), showNext: s.tab !== 'reserve', nextName: NAMES[nt], nextTab: go[nt],
resTitle: s.step === 4 && s.back ? 'Welcome back.' : s.step === 4 ? 'Almost yours.' : s.step === 5 ? 'We can’t wait\nto host you.' : s.step === 6 ? 'Almost\nhome.' : ready ? (n <= 7 ? ['', 'One night', 'Two nights', 'Three nights', 'Four nights', 'Five nights', 'Six nights', 'A whole week'][n] : n + ' nights') + ' to breathe.' : 'A night?\nA week?\nA month?',
resSub: s.step === 4 ? (away >= RULE.holdDays ? 'Dates often fill early.' : 'We’re getting things ready for you.') : s.step === 5 ? 'We’ll leave the light on.' : s.step === 6 ? 'A few details, and the rest is ours to prepare.' : long ? 'For a month or longer, we’ll set it up with you personally.' : up ? (up[0] - n === 1 ? 'Linger one more night' : 'Linger two more nights') + ' and enjoy ' + up[1] + '% off every night.' : pct ? 'You’re enjoying ' + pct + '% off every night.' : n === 1 ? 'Linger a second night and enjoy 5% off both.' : 'The longer you linger, the gentler the rate.',
s1: s.step === 1, s2: s.step === 2, s3: s.step === 3, s4: s.step === 4, s5: s.step === 5, nm: s.name, ph: s.phone, em: s.email, cc: s.cc, ccs: CCS.map((c) => ({ v: c[0], t: c[1] + ' ' + c[0], on: c[0] === s.cc })), setN: (e) => this.setState({ name: e.target.value, err: { ...E, name: '' } }), setE: (e) => this.setState({ email: e.target.value, err: { ...E, email: '' } }), rq: s.req, rqAsk: !s.rq2, rqOpen: s.rq2, openRq: () => this.setState({ rq2: true }), setR: (e) => this.setState({ req: e.target.value }), setC: (e) => this.setState({ cc: e.target.value }),
setP: (e) => { let v = e.target.value, c = s.cc; const hit = v.trim()[0] === '+' && CCS.map((x) => x[0]).filter((x) => v.trim().startsWith(x)).sort((a, b) => b.length - a.length)[0]; if (hit) { c = hit; v = v.trim().slice(hit.length).trim(); } this.setState({ phone: v, cc: c, err: { ...E, phone: '' } }); }, eN: E.name, eP: E.phone, eE: E.email, bN: !!E.name, bP: !!E.phone, bE: !!E.email,
noCal,
toOne: () => this.setState({ step: 1, note: '' }), toTwo: () => { if (noCal) this.loadCal(); else if (long) window.open(MSG + '?text=' + encodeURIComponent(sum), '_blank', 'noopener'); else if (ready && s.qErr) this.quote(); else if (Q1) this.setState({ step: 2, note: '' }); },
toThree: () => { if (!v5.ok) { this.setState({ err: v5.e }); const f = v5.e.name ? 'nm' : v5.e.phone ? 'ph' : 'em'; document.getElementById(f).focus(); } else this.setState({ step: 3, err: {}, note: '' }); },
monthName: name, days, dows: ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'].map((t) => ({ t })),
prev: () => this.month(-1), next: () => this.month(1),
fewer: () => this.setState({ guests: Math.max(1, s.guests - 1) }), more: () => this.setState({ guests: Math.min(3, s.guests + 1) }),
HL, txA: showT && flip, txB: showT && !flip, touch: s.tab !== 'reserve' && !s.q, showRes: s.step === 1 || s.step >= 4, showNav: s.tab !== 'reserve', panelC: s.step === 2 || s.step === 3 ? 'panel card wide' : 'panel card',
veil: s.zoom || (s.tab === 'studio' && s.shot > 0) ? veilOf('off', 'off') : W ? veilOf(W.v, W.mv) : s.tab === 'reserve' && (s.step === 2 || s.step === 3) ? veilOf('dim', 'off') : s.tab === 'home' ? veilOf('sun', 'sun') : s.tab === 'nearby' ? `position:absolute;inset:0;pointer-events:none;--vd:${COR}, linear-gradient(to bottom, rgba(${DK},${tA}), rgba(${DK},${tA}) 33%, rgba(${DK},${(tA * .55).toFixed(2)}) 43%, rgba(${DK},0) 56%), radial-gradient(60% 66% at 6% 98%, rgba(${DK},${Math.min(.86, sh4[2] + .14).toFixed(2)}), rgba(${DK},${Math.min(.8, sh4[2] + .08).toFixed(2)}) 48%, rgba(${DK},0));--vm:${TOPM}, linear-gradient(to bottom, rgba(${DK},${tB}), rgba(${DK},${tB}) 24%, rgba(${DK},${(tB * .55).toFixed(2)}) 33%, rgba(${DK},0) 45%), linear-gradient(to top, rgba(${DK},${sh4[3]}), rgba(${DK},${sh4[3]}) 24%, rgba(${DK},${(sh4[3] * .5).toFixed(2)}) 33%, rgba(${DK},0) 46%)` : veilOf('l', 'off'), arr: !s.ci ? 'Add date' : fmt(s.ci), dep: !s.co ? 'Add date' : fmt(s.co), 
guests: s.guests + (s.guests === 1 ? ' guest' : ' guests'),
hint: s.note && !noteP ? s.note : ready ? nights + ', cleaning included' : s.cal === 'slow' ? 'One moment, checking which dates are open.' : noCal ? '' : picking ? 'Now the day you leave.' : s.moved && s.view === this.shift(s.moved, 1) ? 'Only a few nights are left in ' + MON_L[+s.moved.slice(5) - 1] + ', so we opened ' + MON_L[+s.view.slice(5) - 1] + '.' : 'Choose the day you arrive.',
totalText: Q1 && !long ? peso(total) : ready && !long && !s.qErr ? '…' : '', dayIn: ready ? wd(s.ci) + ' ' + fmt(s.ci) : '', dayOut: ready ? wd(s.co) + ' ' + fmt(s.co) : '', dueText: peso(due), depT: peso(D), offOn: !!(Q1 && !long && Q1.offers && Q1.offers.length), offN: Q1 && Q1.offers && Q1.offers.length ? Q1.offers.join(' and ') + (Q1.offers.length > 1 ? ' are on' : ' is on') : '', stayText: peso(total), nightsText: nights, rateText: Q1 && !Q1.promo && !Q1.auto ? nights + ' at ' + peso(each) : nights, under: long ? '' : ready ? '' : 'Plans change. Cancel free until 5 days before.', range: ready ? fmt(s.ci) + ' to ' + fmt(s.co) : picking ? 'From ' + fmt(s.ci) : 'Your dates',
depWhen: withDep ? 'With this payment' : ready ? 'Later, by ' + fmt(addDays(s.ci, -1)) : '', lampOn: s.tab === 'reserve' && s.step >= 5, ctA: total % 2 === 0, ctB: total % 2 === 1, withDep, depAsk: !depMust, hasDep: true, depMust, depOn: s.dep === 1, flipDep: () => this.setState({ dep: s.dep ? 0 : 1 }), depNote: ready ? 'Fully refundable, or send it by ' + fmt(addDays(s.ci, -1)) : '',
cancelT: away >= 5 ? 'Free to cancel until ' + fmt(addDays(s.ci, -5)) + ', half refunded after.' : 'If plans change, half your stay is refunded' + (withDep ? ', and all of your deposit.' : '.'),
gMin: s.guests === 1, gMax: s.guests === 3, coAsk: s.guests > 1 && !s.co2, coOpen: s.guests > 1 && s.co2, openCo: () => this.setState({ co2: true }), coLab: s.guests === 2 ? 'Add your companion’s name' : 'Add your companions’ names', mates: Array.from({ length: s.guests - 1 }, (_, k) => ({ id: 'mate' + k, v: s.mates[k], put: (e) => { const a = s.mates.slice(); a[k] = e.target.value; this.setState({ mates: a }); }, t: s.guests === 2 ? 'Companion’s name' : (k ? 'Second' : 'First') + ' companion’s name' })),
ways: [['g', 'GCash', 'QR or app'], ['b', 'Bank transfer', 'Any bank app']].map(([k, t, d]) => ({ t, d, q: k === 'g' ? 'GCash' : 'UnionBank', c: k === 'g' ? 'pay' : 'pay b', lg: k === 'g' ? 'lg' : 'lg u', on: s.pay === k, pick: () => this.setState({ pay: k }) })), payLab: s.busy === 'pay' ? 'One moment…' : 'Pay ' + peso(due) + ' with ' + (bank ? 'UnionBank' : 'GCash'), qpC: bank ? 'qp b' : 'qp', nightsN: nights,
goT: bank ? 'Pay by bank' : 'Pay with GCash', s4T: s.rec ? 'All set to send?' : s.back ? 'Welcome back.' : 'Ready when you are.', noRec: !s.rec, hasRec: !!s.rec, way2: bank ? 'UnionBank' : 'GCash', noRecT: () => document.getElementById('rcf').click(), sendRec: () => this.send(), sendL: s.busy === 'send' ? 'Sending…' : 'Send my receipt', busy: !!s.busy, recUrl: s.rec && s.rec.url, recPdf: !!s.rec && !s.rec.url, ownT: away >= RULE.holdDays ? 'Dates often fill early.' : 'Your dates are yours once we confirm.', holdOn: held && !s.rec, holdT: held ? 'Held for you until ' + this.holdAt() : '', scanT: s.rec ? 'Check that the amount and date can be read.' : (bank ? 'Scan with any bank app.' : 'Scan with GCash.') + (held ? ' Held until ' + this.holdAt() + '.' : ''), saveT: s.rec ? 'Check that the amount and date can be read.' : bank ? 'Save the code, then scan it in your bank app.' : 'Save the code, then upload it in GCash’s QR scanner.', openT: s.copied === 'n' ? 'Copied' : 'Copy number', amtT: s.copied === 'a' ? 'Copied' : 'Copy amount', copyAmt: () => this.copy(String(due), 'a'), acT: bank ? '1094 2361 1134' : '0956 011 5744', acD: 'Marifel Suzanne Boncales', again: () => this.copy(bank ? '109423611134' : '09560115744', 'n'), save: () => this.saveQr(), addRec: () => document.getElementById('rcf').click(),
pay: () => this.pay(), otherWay: () => this.setState(s.rec ? { rec: null, note: '' } : { step: 3, note: '', back: false }), qrG: !bank, qrU: bank, qrErr: (e) => { const i = e.currentTarget, k = +(i.dataset.n || 0); if (k > 2) return; i.dataset.n = k + 1; setTimeout(() => { i.src = i.src.split('?')[0] + '?r=' + (k + 1); }, 1500 * (k + 1)); }, note: s.step === 1 && !noteP ? '' : s.note, noteP, noteM: !!s.note && s.step > 2, ask: MSG + '?text=' + encodeURIComponent(sum),
hello: MSG + '?text=' + encodeURIComponent('Hi Cascade Hideaway, I’ve just booked ' + (ready ? fmt(s.ci) + ' to ' + fmt(s.co) : 'a stay') + (dn.ref ? '. My booking is ' + dn.ref : '') + '.'), refB: dn.ref ? 'Booking ' + dn.ref.replace(/^DIR-/, '') : 'Your booking', sentT: peso(dn.due || 0) + ' sent', nextT: dn.up === false ? 'Your request is with your host. Please send your receipt to us on Messenger, so we can match it to your stay.' : '', stUrl: /^https:\/\/cascadereservations-del\.github\.io\/Stay_At_CascadeGSC\/stay\.html#t=/.test(dn.url || '') ? dn.url : null, later: !withDep,
bigQr: !!s.big && s.step === 4, swipe: this.onSwipe = (x, y) => { if (s.big || Math.abs(x) < 56 || Math.abs(x) < Math.abs(y) * 1.6) return; if (s.step === 1) { if (x > 0 && s.view <= today().slice(0, 7)) this.flow(-1); else this.month(x < 0 ? 1 : -1); } else if (x > 0) { if (s.busy) return; if (s.step === 4 && s.rec) this.setState({ rec: null }); else if (s.step > 1 && s.step < 5) this.setState({ step: s.step - 1 }); } }, zoomQr: () => this.setState({ big: !s.big }), zoomA: 'Enlarge the ' + (bank ? 'UnionBank' : 'GCash') + ' QR code',
saves: sv >= 200, svT: peso(sv), svL: withDep ? 'Stay ' + peso(total) + ', about ' + peso(bnb) + ' on Airbnb' : Math.floor((bnb - total) / bnb * 100) + '% less than about ' + peso(bnb) + ' on Airbnb', totL: withDep ? 'Total with deposit' : 'Total today', saveBig: 'You save about ' + peso(sv),
sideQ: s.step === 2 ? '“The hosts took great care of me…”' : s.step === 3 ? '“Always easy to communicate with…”' : '“They are accommodating…”', sideW: s.step === 2 ? 'Von, July 2026' : s.step === 3 ? 'Bianca, November 2026' : 'Dale Anwen, October 2026', stay: ready ? fmt(s.ci) + ' to ' + fmt(s.co) : 'Dates',
notReady: !noCal && (!ready || (!long && !Q1 && !s.qErr)), ctaText: noCal ? 'Try again' : long ? 'Arrange this stay with us' : ready && s.qErr ? 'Check the price again' : ready && !Q1 ? 'Checking the price…' : ready ? 'Continue with these dates' : 'Choose your dates',
ctaC: 'solid cta',
};
}
}

const site = new Site(), P0 = new URLSearchParams(location.search), DATE = /^\d{4}-\d{2}-\d{2}$/;
site.phone = matchMedia('(max-width:760px)').matches;
(() => {
  const s = site.state, k = store('sessionStorage', KEY), h = store('localStorage', HOLD), a = P0.get('checkin'), b = P0.get('checkout'), g = Number(P0.get('guests'));
  if (k) KEEP.forEach((x) => { if (k[x] !== undefined && k[x] !== null) s[x] = k[x]; });
  if (s.step === 4) s.back = true;
  const over = h ? Date.now() - new Date(h.until) : 0; /* below 0 while the hold is live; it is remembered for a day after it ends */
  if (h && (!(over < 864e5) || h.ci < today())) store('localStorage', HOLD, null);
  else if (h && !s.done && !s.hold && !(a && b)) { /* came back in a new tab: the same dates and details, or the details step when some are missing */
    Object.assign(s, { hold: h, ci: h.ci, co: h.co, q1: h.q1, tab: 'reserve', back: true }); WHO.forEach((x) => { if (h[x] !== undefined) s[x] = h[x]; });
    s.step = !site.valid(s).ok ? 2 : over < 0 ? 4 : 3;
  }
  if (g >= 1 && g <= RULE.maxGuests) s.guests = g;
  if (a && b && DATE.test(a) && DATE.test(b) && a < b && a >= today()) Object.assign(s, site.fresh(), { ci: a, co: b, tab: 'reserve', view: a.slice(0, 7) });
  if (s.ci && s.ci < today() && !s.done) Object.assign(s, site.fresh());
  if (s.view < today().slice(0, 7)) s.view = today().slice(0, 7);
  if (!location.hash && s.tab === 'reserve') history.replaceState(null, '', location.pathname + location.search + '#' + site.hash());
})();
document.getElementById('rcf').addEventListener('change', (e) => { site.pick(e.target.files[0]); e.target.value = ''; });
site.mount(document.getElementById('tpl'), document.getElementById('app'));
document.documentElement.classList.add('on');

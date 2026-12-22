// Chains' opening hours from All The Places (https://www.alltheplaces.xyz, CC0: what chains' own store
// finders say, crawled weekly), one small gzipped SQLite file per US state, for the Foodie Notes app.
//
//   node tools/chain-hours.mjs pick                       # the newest usable run, as key=value lines
//   node tools/chain-hours.mjs build <output.zip> <run>   # cut it into tools/out/chains, and check it
//
// Node 24 (node:sqlite), no packages. tools/chain-hours.ps1 downloads, builds and publishes.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import crypto from 'node:crypto';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const TOOLS = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.dirname(TOOLS);
const OUT = path.join(TOOLS, 'out', 'chains');
const MANIFEST = path.join(ROOT, 'chain-hours.json');
const RUNS = 'https://data.alltheplaces.xyz/runs/history.json';
const REPO = process.env.GITHUB_REPOSITORY || 'blightfang52/foodie-notes-data';
const DAY = 86_400_000;

const fail = (text) => { console.log(`::error::${text}`); process.exit(1); };

// ---- Which run.

const utc = (y, m, d) => Date.UTC(y, m - 1, d);

/** Days most restaurants keep other hours. Chains' sites often give the coming week's, not the usual ones. */
export function holidays(year) {
  const nov1 = new Date(utc(year, 11, 1)).getUTCDay();
  const thanksgiving = utc(year, 11, 1 + ((4 - nov1 + 7) % 7) + 21);
  // Easter Sunday (the anonymous Gregorian method).
  const a = year % 19, b = Math.floor(year / 100), c = year % 100;
  const h = (19 * a + b - Math.floor(b / 4) - Math.floor((b - Math.floor((b + 8) / 25) + 1) / 3) + 15) % 30;
  const l = (32 + 2 * (b % 4) + 2 * Math.floor(c / 4) - h - (c % 4)) % 7;
  const m = Math.floor((a + 11 * h + 22 * l) / 451);
  const month = Math.floor((h + l - 7 * m + 114) / 31), day = ((h + l - 7 * m + 114) % 31) + 1;
  return [utc(year, 1, 1), utc(year, month, day), utc(year, 7, 4), thanksgiving, utc(year, 12, 24), utc(year, 12, 25), utc(year, 12, 31)];
}

/** Whether a run's hours are for ordinary days: no holiday from its start to a week after its end. */
export function ordinary(start, end) {
  const from = Math.floor(start / DAY) * DAY, to = end + 7 * DAY;
  return ![new Date(from).getUTCFullYear(), new Date(to).getUTCFullYear()].flatMap(holidays).some((d) => d >= from && d <= to);
}

/** The newest finished run with ordinary hours and about as many places as the runs before it. */
export function pickRun(runs) {
  const done = runs.filter((r) => r.output_url && r.end_time && r.total_lines > 0);
  const sizes = done.slice(-9).map((r) => r.total_lines).sort((x, y) => x - y);
  const usual = sizes[Math.floor(sizes.length / 2)];
  return done.filter((r) => r.total_lines > usual * 0.7 && ordinary(Date.parse(r.start_time), Date.parse(r.end_time)))
    .sort((x, y) => (x.run_id < y.run_id ? 1 : -1))[0] ?? null;
}

/** "2026-12-05-13-32-33" as the release's name: its day. */
const releaseOf = (runId) => runId.slice(0, 10);

// ---- Reading the zip: one GeoJSON file per spider, a place per line.

function members(fd, size) {
  const read = (at, n) => { const b = Buffer.alloc(n); fs.readSync(fd, b, 0, n, at); return b; };
  const tailAt = Math.max(0, size - 66_000), tail = read(tailAt, size - tailAt);
  const end = tail.lastIndexOf(Buffer.from([0x50, 0x4b, 5, 6]));
  if (end < 0) fail('the zip has no list of files');
  let cdSize = tail.readUInt32LE(end + 12), cdAt = tail.readUInt32LE(end + 16);
  const end64 = tail.lastIndexOf(Buffer.from([0x50, 0x4b, 6, 6]));
  if (end64 >= 0) { cdSize = Number(tail.readBigUInt64LE(end64 + 40)); cdAt = Number(tail.readBigUInt64LE(end64 + 48)); }
  const cd = read(cdAt, cdSize), out = [];
  for (let i = 0; i < cd.length && cd.readUInt32LE(i) === 0x02014b50;) {
    const n = cd.readUInt16LE(i + 28), x = cd.readUInt16LE(i + 30), k = cd.readUInt16LE(i + 32);
    let packed = cd.readUInt32LE(i + 20), at = cd.readUInt32LE(i + 42);
    const full = cd.readUInt32LE(i + 24) === 0xffffffff;
    for (let j = i + 46 + n; j < i + 46 + n + x;) {
      const id = cd.readUInt16LE(j), l = cd.readUInt16LE(j + 2);
      if (id === 1) {
        let q = j + 4;
        if (full) q += 8;
        if (packed === 0xffffffff) { packed = Number(cd.readBigUInt64LE(q)); q += 8; }
        if (at === 0xffffffff) at = Number(cd.readBigUInt64LE(q));
      }
      j += 4 + l;
    }
    out.push({ name: cd.toString('utf8', i + 46, i + 46 + n), packed, at, method: cd.readUInt16LE(i + 10) });
    i += 46 + n + x + k;
  }
  return out.map((f) => {
    const h = read(f.at, 30);
    return { ...f, dataAt: f.at + 30 + h.readUInt16LE(26) + h.readUInt16LE(28) };
  });
}

const FOOD = {
  amenity: new Set(['restaurant', 'cafe', 'fast_food', 'bar', 'pub', 'ice_cream', 'food_court', 'biergarten']),
  shop: new Set(['bakery', 'pastry', 'confectionery', 'tea', 'coffee', 'deli', 'chocolate']),
};
// Checked on each line before the slow JSON.parse.
const MAYBE = /"(?:amenity|shop)"\s*:\s*"(?:restaurant|cafe|fast_food|bar|pub|ice_cream|food_court|biergarten|bakery|pastry|confectionery|tea|coffee|deli|chocolate)"/;

const STATE_NAMES = Object.fromEntries(('AL Alabama,AK Alaska,AZ Arizona,AR Arkansas,CA California,CO Colorado,CT Connecticut,DE Delaware,' +
  'DC District of Columbia,FL Florida,GA Georgia,HI Hawaii,ID Idaho,IL Illinois,IN Indiana,IA Iowa,KS Kansas,KY Kentucky,LA Louisiana,ME Maine,' +
  'MD Maryland,MA Massachusetts,MI Michigan,MN Minnesota,MS Mississippi,MO Missouri,MT Montana,NE Nebraska,NV Nevada,NH New Hampshire,' +
  'NJ New Jersey,NM New Mexico,NY New York,NC North Carolina,ND North Dakota,OH Ohio,OK Oklahoma,OR Oregon,PA Pennsylvania,RI Rhode Island,' +
  'SC South Carolina,SD South Dakota,TN Tennessee,TX Texas,UT Utah,VT Vermont,VA Virginia,WA Washington,WV West Virginia,WI Wisconsin,WY Wyoming')
  .split(',').map((s) => [s.slice(3).toLowerCase(), s.slice(0, 2)]));

/** The states a place goes in: the one it says it's in if its position agrees, else each whose box it's in. */
export function statesOf(said, lat, lng, boxes) {
  const inside = boxes.filter((b) => lat >= b.south && lat <= b.north && lng >= b.west && lng <= b.east).map((b) => b.state);
  const s = String(said ?? '').trim(), code = STATE_NAMES[s.toLowerCase()] ?? s.toUpperCase();
  if (boxes.some((b) => b.state === code)) return inside.includes(code) ? [code] : [];
  return s ? [] : inside;
}

/** One line of a spider's file as a place with hours, or null. */
export function placeOf(line, boxes) {
  if (!MAYBE.test(line)) return null;
  let o;
  try { o = JSON.parse(line.trim().replace(/,$/, '')); } catch { return null; }
  const p = o.properties ?? {}, c = o.geometry?.type === 'Point' ? o.geometry.coordinates : null;
  if (!c || !Number.isFinite(c[0]) || !Number.isFinite(c[1])) return null;
  if (!FOOD.amenity.has(p.amenity) && !FOOD.shop.has(p.shop)) return null;
  if (p.end_date || (p['addr:country'] && p['addr:country'] !== 'US')) return null;
  const hours = String(p.opening_hours ?? '').trim();
  const name = String(p.name ?? '').trim() || String(p.brand ?? '').trim();
  if (!hours || !/\d/.test(hours) || hours.length > 500 || !name) return null;
  const states = statesOf(p['addr:state'], c[1], c[0], boxes);
  if (!states.length) return null;
  const brand = String(p.brand ?? '').trim();
  return { states, spider: p['@spider'] ?? '', name, brand: brand && brand !== name ? brand : null, lat: Math.round(c[1] * 1e6) / 1e6, lng: Math.round(c[0] * 1e6) / 1e6, hours };
}

// ---- Building.

async function build(zip, runId) {
  const { DatabaseSync } = await import('node:sqlite');
  const boxes = fs.readFileSync(path.join(TOOLS, 'state-boxes.csv'), 'utf8').trim().split(/\r?\n/).slice(1).map((l) => {
    const [state, south, west, north, east] = l.split(',');
    // A little wider: the boxes are rounded.
    return { state, south: +south - 0.02, west: +west - 0.02, north: +north + 0.02, east: +east + 0.02 };
  });
  const byState = new Map(boxes.map((b) => [b.state, new Map()]));
  const fd = fs.openSync(zip, 'r');
  const files = members(fd, fs.fstatSync(fd).size).filter((f) => f.name.endsWith('.geojson') && f.packed > 0);
  console.log(`${files.length} spiders in run ${runId}`);
  const bySpider = new Map();
  let broken = 0;
  for (const f of files) {
    try {
      const raw = fs.createReadStream(zip, { start: f.dataAt, end: f.dataAt + f.packed - 1, highWaterMark: 1 << 20 });
      const text = f.method ? raw.pipe(zlib.createInflateRaw()) : raw;
      raw.on('error', (e) => text.destroy(e));
      let failed = null;
      text.on('error', (e) => { failed = e; });
      for await (const line of readline.createInterface({ input: text, crlfDelay: Infinity })) {
        const p = placeOf(line, boxes);
        if (!p) continue;
        bySpider.set(p.spider, (bySpider.get(p.spider) ?? 0) + 1);
        // The same place from two spiders (a chain's US one and its worldwide one) once.
        for (const s of p.states) byState.get(s).set(`${p.name}|${p.lat.toFixed(4)}|${p.lng.toFixed(4)}`, p);
      }
      if (failed) throw failed;
    } catch (e) { broken++; console.log(`::warning::${f.name}: ${e.message}`); }
  }
  fs.closeSync(fd);
  if (broken > 20) fail(`${broken} spiders' files couldn't be read`);
  console.log(`Chains: ${bySpider.size}. Largest: ${[...bySpider].sort((a, b) => b[1] - a[1]).slice(0, 25).map(([s, n]) => `${s} ${n}`).join(', ')}`);

  fs.rmSync(OUT, { recursive: true, force: true });
  fs.mkdirSync(OUT, { recursive: true });
  const release = releaseOf(runId), states = [];
  for (const [state, map] of [...byState].sort()) {
    const places = [...map.values()].sort((a, b) => a.lat - b.lat || a.lng - b.lng);
    if (!places.length) fail(`${state}: no places`);
    const file = path.join(OUT, `${state}.sqlite`);
    const db = new DatabaseSync(file);
    db.exec('PRAGMA journal_mode = OFF; CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT); CREATE TABLE places (name TEXT NOT NULL, brand TEXT, lat REAL NOT NULL, lng REAL NOT NULL, hours TEXT NOT NULL); BEGIN');
    const meta = db.prepare('INSERT INTO meta VALUES (?, ?)');
    for (const kv of [['format', '1'], ['state', state], ['release', release], ['source', `All The Places run ${runId}, CC0 1.0`]]) meta.run(...kv);
    const add = db.prepare('INSERT INTO places VALUES (?, ?, ?, ?, ?)');
    for (const p of places) add.run(p.name, p.brand, p.lat, p.lng, p.hours);
    db.exec('COMMIT; CREATE INDEX places_lat ON places (lat, lng); VACUUM');
    db.close();
    const plain = fs.readFileSync(file), gz = zlib.gzipSync(plain, { level: 9 });
    fs.writeFileSync(`${file}.gz`, gz);
    fs.rmSync(file);
    const lats = places.map((p) => p.lat), lngs = places.map((p) => p.lng);
    states.push({
      state, file: `${state}.sqlite.gz`, places: places.length, size: gz.length, unpacked: plain.length,
      sha256: crypto.createHash('sha256').update(gz).digest('hex'),
      box: [Math.min(...lats), Math.min(...lngs), Math.max(...lats), Math.max(...lngs)],
    });
  }
  const total = states.reduce((s, e) => s + e.places, 0);
  console.log(`${total} places with hours, ${(states.reduce((s, e) => s + e.size, 0) / 1e6).toFixed(1)} MB: ${states.map((e) => `${e.state} ${e.places}`).join(', ')}`);

  // Checks against the last release: a big chain's crawler breaking shows as a drop.
  const old = fs.existsSync(MANIFEST) ? JSON.parse(fs.readFileSync(MANIFEST, 'utf8')) : null;
  if (old) {
    const was = old.states.reduce((s, e) => s + e.places, 0);
    if (total < was * 0.8 || total > was * 1.3) fail(`${total} places, was ${was}`);
    for (const e of old.states) {
      const now = states.find((s) => s.state === e.state)?.places ?? 0;
      if (now < e.places * 0.6 || now > e.places * 1.7) fail(`${e.state}: ${now} places, was ${e.places}`);
    }
  } else if (total < 50_000) fail(`only ${total} places`);
  fs.writeFileSync(path.join(OUT, 'chain-hours.json'), JSON.stringify({
    format: 1, release, run: runId, credit: 'All The Places (alltheplaces.xyz), CC0 1.0',
    filesUrl: `https://github.com/${REPO}/releases/download/chains-${release}/`, states,
  }, null, 1) + '\n');
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  const [what, zip, run] = process.argv.slice(2);
  if (what === 'pick') {
    const res = await fetch(RUNS);
    if (!res.ok) fail(`All The Places' list of runs: HTTP ${res.status}`);
    const r = pickRun(await res.json());
    if (!r) fail('no usable run');
    const old = fs.existsSync(MANIFEST) ? JSON.parse(fs.readFileSync(MANIFEST, 'utf8')).run : '';
    console.log(`run=${r.run_id}\nurl=${r.output_url}\nrelease=${releaseOf(r.run_id)}\nnew=${r.run_id > old}`);
  } else if (what === 'build' && zip && run) {
    await build(zip, run);
  } else fail('usage: chain-hours.mjs pick | build <output.zip> <run>');
}

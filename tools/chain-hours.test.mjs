// node --test tools/chain-hours.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { holidays, ordinary, pickRun, placeOf, statesOf } from './chain-hours.mjs';

const day = (t) => new Date(t).toISOString().slice(0, 10);
const boxes = [{ state: 'CA', south: 32, west: -125, north: 42, east: -114 }, { state: 'NV', south: 35, west: -120, north: 42, east: -114 }];

test('holidays', () => {
  assert.deepEqual(holidays(2026).map(day), ['2026-01-01', '2026-04-05', '2026-07-04', '2026-11-26', '2026-12-24', '2026-12-25', '2026-12-31']);
  assert.equal(day(holidays(2027)[1]), '2027-03-28');
  assert.equal(day(holidays(2027)[3]), '2027-11-25');
});

test('a run near a holiday is passed over', () => {
  const ok = (a, b) => ordinary(Date.parse(a), Date.parse(b));
  assert.ok(ok('2026-12-05T13:32:33Z', '2026-12-09T11:35:25Z'));
  assert.ok(!ok('2026-12-19T13:33:01Z', '2026-12-21T22:22:44Z'));
  assert.ok(!ok('2026-12-26T13:33:01Z', '2026-12-29T22:22:44Z'));
  assert.ok(ok('2027-01-02T13:33:01Z', '2027-01-05T22:22:44Z'));
});

test('the newest ordinary, whole run is picked', () => {
  const run = (d, end, lines = 45e6) => ({ run_id: `${d}-13-32-33`, output_url: 'x', start_time: `${d}T13:32:33Z`, end_time: `${end}T11:00:00Z`, total_lines: lines });
  const runs = [run('2026-10-31', '2026-11-04'), run('2026-11-07', '2026-11-11'), run('2026-11-28', '2026-12-02'), run('2026-12-05', '2026-12-09'), run('2026-12-12', '2026-12-13', 9e6), run('2026-12-19', '2026-12-21')];
  assert.equal(pickRun(runs).run_id, '2026-12-05-13-32-33');
});

test('states', () => {
  assert.deepEqual(statesOf('California', 37, -122, boxes), ['CA']);
  assert.deepEqual(statesOf('nv', 36, -115, boxes), ['NV']);
  assert.deepEqual(statesOf(null, 36, -115, boxes), ['CA', 'NV']);
  assert.deepEqual(statesOf('CA', 45, -122, boxes), []);
  assert.deepEqual(statesOf('ON', 37, -122, boxes), []);
});

test('places', () => {
  const line = (p, geometry = { type: 'Point', coordinates: [-122.0312345678, 37.32] }) => JSON.stringify({ type: 'Feature', properties: { '@spider': 's', name: 'Blaze Pizza', amenity: 'fast_food', opening_hours: 'Mo-Su 11:00-22:00', 'addr:country': 'US', 'addr:state': 'CA', ...p }, geometry }) + ',';
  assert.deepEqual(placeOf(line({ brand: 'Blaze' }), boxes), { states: ['CA'], spider: 's', name: 'Blaze Pizza', brand: 'Blaze', lat: 37.32, lng: -122.031235, hours: 'Mo-Su 11:00-22:00' });
  assert.equal(placeOf(line({ brand: 'Blaze Pizza' }), boxes).brand, null);
  assert.equal(placeOf(line({ amenity: 'bank' }), boxes), null);
  assert.equal(placeOf(line({ opening_hours: '' }), boxes), null);
  assert.equal(placeOf(line({ 'addr:country': 'CA' }), boxes), null);
  assert.equal(placeOf(line({}, null), boxes), null);
});

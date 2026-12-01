import { describe, expect, it } from 'vitest';
import { deliveryState, validateDeliveryStops } from '../src/core/delivery.js';

function fixture() {
  return { start: '2026-12-01', end: '2026-12-02', deliveryStops: [{
    id: 'dock', orderRef: 'PO-108', destination: 'North dock', plannedDate: '2026-12-01', events: [
      { id: 'a', kind: 'departed', at: '2026-12-01T09:00:00.000Z', note: '' },
      { id: 'b', kind: 'failed', at: '2026-12-01T10:00:00.000Z', note: 'Dock was closed' },
      { id: 'c', kind: 'departed', at: '2026-12-02T09:00:00.000Z', note: '' },
      { id: 'd', kind: 'delivered', at: '2026-12-02T10:00:00.000Z', note: 'Slip 108' },
    ],
  }] };
}

describe('delivery attempts on an assigned vehicle', () => {
  it('retains both attempts in order and accepts older projects', () => {
    const assignment = fixture();
    expect(() => validateDeliveryStops(assignment)).not.toThrow();
    expect(deliveryState(assignment.deliveryStops[0])).toBe('delivered');
    expect(() => validateDeliveryStops({})).not.toThrow();
  });
  it.each([
    (s) => { s.events.splice(2, 1); },
    (s) => { s.events[1].note = '   '; },
    (s) => { s.events[3].note = ''; },
    (s) => { s.events[1].at = s.events[0].at; },
    (s) => { s.events[3].at = '2026-12-02T24:00:00.000Z'; },
    (s) => { s.events[1].id = s.events[0].id; },
    (s) => { s.events[0].actor = 'forged'; },
    (s) => { s.plannedDate = '2026-02-30'; },
  ])('rejects invalid dates, event history or evidence', (change) => {
    const a = fixture();
    change(a.deliveryStops[0]);
    expect(() => validateDeliveryStops(a)).toThrow();
  });
  it('checks the actual operator shift in the depot time zone', () => {
    const a = fixture();
    a.deliveryStops[0].events[0].at = '2026-11-30T23:00:00.000Z';
    expect(() => validateDeliveryStops(a, 'Asia/Tokyo')).not.toThrow();
    expect(() => validateDeliveryStops(a, 'America/Los_Angeles')).toThrow();
  });
});

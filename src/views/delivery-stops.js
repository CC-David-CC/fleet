import { app, canEdit, lookup } from '../app.js';
import { deliveryState, nextDeliveryEvents, validateDeliveryStops } from '../core/delivery.js';
import { newId } from '../core/ids.js';
import { h } from '../ui/dom.js';
import { openFormDialog } from '../ui/form.js';
import { toast } from '../ui/toast.js';

const status = { planned: 'Planned', departed: 'En route', failed: 'Failed delivery', delivered: 'Delivered' };
const action = { departed: 'Record departure', failed: 'Report failed delivery', delivered: 'Record delivery' };

function assignmentLabel(assignment) {
  return [lookup.vehicleName(assignment.vehicleId), lookup.contactName(assignment.contactId),
    assignment.start + (assignment.end ? ' – ' + assignment.end : ' onward')].join(' · ');
}

function updateStops(id, change) {
  const assignment = app.store.get('assignments', id);
  if (!assignment) {
    toast('Choose an existing vehicle assignment.', { type: 'error' });
    return false;
  }
  try {
    const deliveryStops = change(assignment.deliveryStops ?? []);
    validateDeliveryStops({ ...assignment, deliveryStops }, app.depot?.zone);
    app.store.patch('assignments', id, { deliveryStops });
    return true;
  } catch (error) {
    toast(error.message, { type: 'error' });
    return false;
  }
}

function planStop() {
  const assignments = app.store.all('assignments');
  return openFormDialog({
    title: 'Plan delivery stop',
    record: { assignmentId: assignments.length === 1 ? assignments[0].id : '', plannedDate: app.today() },
    fields: [
      { id: 'assignmentId', label: 'Vehicle and operator', type: 'select', required: true,
        options: assignments.map((a) => ({ value: a.id, label: assignmentLabel(a) })), span: 2 },
      { id: 'orderRef', label: 'Order reference', required: true },
      { id: 'plannedDate', label: 'Planned date', type: 'date', required: true },
      { id: 'destination', label: 'Destination', required: true, span: 2 },
    ],
    onSave: ({ assignmentId, orderRef, destination, plannedDate }) => updateStops(assignmentId,
      (stops) => [...stops, { id: newId(), orderRef: orderRef.trim(), destination: destination.trim(), plannedDate, events: [] }]),
  });
}

function recordEvent(assignmentId, stopId, kind) {
  const noteLabel = kind === 'failed' ? 'Failure reason' : kind === 'delivered' ? 'Delivery receipt reference' : 'Departure note';
  return openFormDialog({
    title: action[kind], record: { at: new Date().toISOString(), note: '' },
    fields: [
      { id: 'at', label: 'Event time (UTC)', required: true, span: 2, hint: 'YYYY-MM-DDTHH:mm:ss.sssZ' },
      { id: 'note', label: noteLabel, type: 'textarea', required: kind !== 'departed', span: 2 },
    ],
    onSave: ({ at, note }) => updateStops(assignmentId, (stops) => {
      if (!stops.some((s) => s.id === stopId)) throw new Error('This stop is no longer on the assignment.');
      return stops.map((s) => s.id !== stopId ? s : { ...s, events: [...s.events, { id: newId(), kind, at: at.trim(), note: note?.trim() || '' }] });
    }),
  });
}

function stopCard(assignment, stop) {
  const state = deliveryState(stop);
  const managed = stop.orderRef === 'DR-' + stop.id.toUpperCase();
  return h('section.card', h('h2', stop.orderRef), h('p', stop.destination),
    h('p', assignmentLabel(assignment)), h('p', 'Planned for ' + stop.plannedDate), h('strong', status[state]),
    stop.events.length ? h('ol', stop.events.map((e) => h('li', h('time', { dateTime: e.at }, e.at),
      ' · ', e.kind === 'departed' ? 'Departed' : status[e.kind], e.note ? ' · ' + e.note : ''))) : null,
    managed ? h('p', 'Managed in Delivery runs') : null,
    !managed && canEdit('assignments') ? h('div.actions', nextDeliveryEvents[state].map((kind) => h('button.btn', {
      type: 'button', onClick: () => recordEvent(assignment.id, stop.id, kind),
    }, action[kind]))) : null);
}

export function render(ctx) {
  const body = ctx.live(() => {
    const assignments = app.store.all('assignments');
    const cards = assignments.flatMap((a) => (a.deliveryStops ?? []).map((stop) => stopCard(a, stop)));
    return h('div', h('header.page-header', h('h1', 'Delivery stops'),
      canEdit('assignments') && assignments.length ? h('button.btn.primary', { type: 'button', onClick: planStop }, 'Plan stop') : null),
    cards.length ? cards : h('p', assignments.length ? 'No stops planned for this depot.' : 'Add a vehicle assignment to plan a delivery.',
      assignments.length ? null : h('a.btn', { href: '#/assignments' }, 'Vehicle assignments')));
  }, ['assignments', 'contacts', 'vehicles']);
  return { node: h('div.page', body), title: 'Delivery stops' };
}

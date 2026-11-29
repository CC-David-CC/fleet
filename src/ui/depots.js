import { app } from '../app.js';
import { toCSV, downloadText } from '../core/csv.js';
import { addDays } from '../core/dates.js';
import { depotReport } from '../core/depots.js';
import { formatMoney } from '../core/money.js';
import { CURRENCIES } from '../core/settings.js';
import { h } from './dom.js';
import { openDialog } from './dialog.js';
import { toast } from './toast.js';

export function depotTools(depots, active, { canLeave, switchDepot, saveDepot }) {
  const picker = h('select.select.sm', { 'aria-label': 'Fleet depot' },
    depots.map((depot, index) => h('option', { value: String(index) }, depot.profile?.name ?? 'Default fleet')));
  picker.value = String(depots.indexOf(active));
  picker.addEventListener('change', async () => {
    const target = depots[Number(picker.value)];
    picker.value = String(depots.indexOf(active));
    if (target !== active && await canLeave()) switchDepot(target);
  });

  async function chooseEditor(existing) {
    if (await canLeave()) openDepotEditor(existing, active, saveDepot);
  }

  return h('div.fleet-depots', { 'aria-label': 'Fleet depots' },
    picker,
    active.profile ? h('span.depot-zone.subtle', `${active.profile.zone} · ${active.store.state.settings.currency}`) : null,
    h('button.btn.sm', { type: 'button', onClick: () => chooseEditor(active) },
      active.profile ? 'Rename depot' : 'Name depot'),
    depots[0].profile
      ? h('button.btn.sm', { type: 'button', onClick: () => chooseEditor(null) }, 'Add depot') : null,
    depots.length > 1
      ? h('button.btn.sm', { type: 'button', onClick: () => openDepotReport(depots) }, 'Depot report') : null,
  );
}

function field(label, control) {
  return h('label.depot-field', h('span', label), control);
}

function openDepotEditor(existing, active, saveDepot) {
  const profile = existing?.profile;
  const name = h('input.input', { name: 'depot-name', type: 'text', required: true, maxlength: 80, value: profile?.name ?? '' });
  const zone = h('input.input', {
    name: 'depot-zone', type: 'text', required: true, readonly: profile ? true : null,
    value: profile?.zone ?? Intl.DateTimeFormat().resolvedOptions().timeZone,
  });
  const currentCurrency = active.store.state.settings.currency;
  const currency = h('select.select', { name: 'depot-currency' },
    CURRENCIES.map((code) => h('option', { value: code }, code)));
  currency.value = currentCurrency;
  const error = h('p.notice.error', { role: 'alert', hidden: true });
  const save = h('button.btn.primary', { type: 'button' }, 'Save depot');
  const { close, dialog } = openDialog({
    title: profile ? 'Rename depot' : existing ? 'Name the default fleet' : 'Add depot',
    body: h('div.stack', field('Depot name', name), field('Time zone', zone),
      existing ? h('p.subtle', `Existing Fleet currency: ${currentCurrency}.`) : field('Currency', currency),
      profile ? null : h('p.subtle', 'Use an IANA time zone. The depot calendar and cost currency stay fixed after setup.'),
      error),
    footer: save,
  });
  async function submit() {
    save.disabled = true;
    try {
      const next = await saveDepot(existing, { name: name.value, zone: zone.value, currency: currency.value });
      close(next);
    } catch (failure) {
      error.hidden = false;
      error.textContent = failure.message;
      save.disabled = false;
    }
  }
  save.addEventListener('click', submit);
  dialog.addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && (event.target === name || event.target === zone)) {
      event.preventDefault();
      submit();
    }
  });
}

function openDepotReport(depots) {
  const local = app.today();
  const from = h('input.input', { type: 'date', value: addDays(local, -29), 'aria-label': 'From' });
  const to = h('input.input', { type: 'date', value: local, 'aria-label': 'Until' });
  const view = h('div.depot-report-table');
  const exportButton = h('button.btn.primary', { type: 'button' }, 'Download depot CSV');
  const columns = ['Depot', 'Time zone', 'Local date', 'Currency', 'Active vehicles', 'Archived vehicles',
    'Inspections', 'Open issues', 'Fuel', 'Service', 'Other', 'Total'];
  let rows = [];
  function render() {
    exportButton.disabled = !from.value || !to.value || to.value < from.value;
    if (exportButton.disabled) {
      view.textContent = 'Choose the start and end dates.';
      return;
    }
    rows = depotReport(depots, { from: from.value, to: to.value });
    view.replaceChildren(h('table',
      h('thead', h('tr', columns.map((column) => h('th', { scope: 'col' }, column)))),
      h('tbody', rows.map((row) => h('tr',
        h('th', { scope: 'row' }, row.name),
        [row.zone, row.localDate, row.currency, row.active, row.archived, row.inspections, row.openIssues,
          ...[row.fuel, row.service, row.other, row.total].map((cost) => formatMoney(cost, row.currency))]
          .map((value) => h('td', String(value))),
      ))),
    ));
  }
  from.addEventListener('change', render);
  to.addEventListener('change', render);
  exportButton.addEventListener('click', () => {
    const money = (amount) => (amount / 100).toFixed(2);
    downloadText(`fleet-depots-${from.value}_${to.value}.csv`, toCSV([
      ['From', 'Until', ...columns],
      ...rows.map((row) => [from.value, to.value, row.name, row.zone, row.localDate, row.currency,
        row.active, row.archived, row.inspections, row.openIssues, ...[row.fuel, row.service, row.other, row.total].map(money)]),
    ]));
    toast('Depot report downloaded');
  });
  render();
  openDialog({
    title: 'Depot report', size: 'wide',
    body: h('div.stack',
      h('p', 'Dates apply in each depot’s local calendar. Vehicle counts and open issues show the current state. Costs stay in each depot’s own currency.'),
      h('div.row.gap-4', field('From', from), field('Until', to)),
      view),
    footer: exportButton,
  });
}

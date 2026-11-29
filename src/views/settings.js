import { h } from '../ui/dom.js';
import { icon } from '../ui/icons.js';
import { app, canManageSettings } from '../app.js';
import { toast } from '../ui/toast.js';
import { confirmDialog } from '../ui/dialog.js';
import { buildForm } from '../ui/form.js';
import { segmented } from '../ui/components.js';
import { getThemeMode, setThemeMode } from '../ui/theme.js';
import { CURRENCIES, STATUS_COLORS } from '../core/settings.js';
import { newId } from '../core/ids.js';

const SECTIONS = [
  { id: 'general', label: 'General', icon: 'settings' },
  { id: 'vehicles', label: 'Vehicles', icon: 'truck' },
  { id: 'lists', label: 'Lists', icon: 'list' },
  { id: 'appearance', label: 'Appearance', icon: 'sun' },
];

export function render(ctx) {
  const section = SECTIONS.some((s) => s.id === ctx.params.section) ? ctx.params.section : 'general';
  const nav = h(
    'nav.settings-nav',
    { 'aria-label': 'Settings sections' },
    h('ul', SECTIONS.map((s) => h('li', h('a', { href: `#/settings/${s.id}`, 'aria-current': s.id === section ? 'page' : null }, icon(s.icon, 16), s.label)))),
  );
  const readOnly = !canManageSettings() && section !== 'appearance';
  dirtyCheck = null;
  const pages = {general,vehicles,lists,appearance};
  const body = pages[section](readOnly);
  return {
    node: h('div.page.settings-page', h('header.page-header', h('div.titles', h('h1', 'Settings'))), h('div.settings-layout', nav, h('div.settings-body', readOnly ? h('div.notice.warning', icon('lock'), h('span', 'Only the fleet owner and admins can change these settings.')) : null, body))),
    title: 'Settings',
    dirty: () => dirtyCheck?.() || false,
  };
}

let dirtyCheck = null;

function saveBar(form, onSave) {
  dirtyCheck = () => form.dirty();
  return h('div.settings-save', h('button.btn.primary', { type: 'button', onClick: () => form.validate() && (onSave(form.values()), form.markClean(), toast('Settings saved')) }, 'Save changes'));
}

function general(readOnly) {
  const s = app.settings();
  const form = buildForm({
    record: { name: s.company.name, distance: s.units.distance, volume: s.units.volume, currency: s.currency, weekStart: String(s.weekStart), laborRate: s.laborRate, dueDays: s.dueSoon.days, dueMeter: s.dueSoon.meter, fromInspections: s.issues?.fromInspections !== false },
    sections: [
      { id: 'fleet', title: 'Fleet', fields: [{ id: 'name', label: 'Fleet or company name', span: 2 }] },
      {
        id: 'units',
        title: 'Units and currency',
        columns: 3,
        intro: 'Changing units relabels numbers; it does not convert values you already entered.',
        fields: [
          { id: 'distance', label: 'Distance', type: 'select', required: true, options: () => [{ value: 'mi', label: 'Miles' }, { value: 'km', label: 'Kilometers' }] },
          { id: 'volume', label: 'Fuel volume', type: 'select', required: true, options: () => [{ value: 'gal', label: 'Gallons (US)' }, { value: 'L', label: 'Liters' }] },
          { id: 'currency', label: 'Currency', type: 'select', required: true, options: () => CURRENCIES },
          { id: 'weekStart', label: 'Week starts on', type: 'select', required: true, options: () => [{ value: '0', label: 'Sunday' }, { value: '1', label: 'Monday' }] },
        ],
      },
      {
        id: 'maintenance',
        title: 'Maintenance defaults',
        fields: [
          { id: 'laborRate', label: 'Shop labor rate per hour', type: 'money', hint: 'Prefilled on new work order and service lines.' },
          { id: 'dueDays', label: 'Due soon, days before', type: 'number', min: 0, required: true },
          { id: 'dueMeter', label: 'Due soon, meter before', type: 'number', min: 0, required: true },
          { id: 'fromInspections', label: 'Inspections', type: 'switch', checkLabel: 'Open an issue for every failed inspection item', span: 2 },
        ],
      },
    ],
  });
  if (app.depot) {
    const currency = form.node.querySelector('[name="currency"]');
    if (currency) currency.disabled = true;
  }
  if (readOnly) form.node.querySelectorAll('input,select,textarea,button').forEach((el) => (el.disabled = true));
  return h(
    'div',
    form.node,
    readOnly
      ? null
      : saveBar(form, (v) =>
          app.store.saveSettings({ company: { name: v.name }, units: { distance: v.distance, volume: v.volume }, currency: app.depot ? s.currency : v.currency, weekStart: Number(v.weekStart), laborRate: v.laborRate, dueSoon: { days: v.dueDays, meter: v.dueMeter }, issues: { fromInspections: v.fromInspections } }),
        ),
  );
}

/** Editable list of strings (types, categories). */
function stringList(title, key, intro, readOnly) {
  let list = [...(app.settings()[key] || [])];
  const ul = h('ul.edit-list');
  const draw = () =>
    ul.replaceChildren(
      ...list.map((v, i) => {
        const inp = h('input.input.sm', { type: 'text', value: v, 'aria-label': `${title} ${i + 1}`, disabled: readOnly || null });
        inp.addEventListener('change', () => {
          const next = inp.value.trim();
          // An emptied name is not saved, so show the saved one again.
          if (!next) return (inp.value = list[i]);
          if (list.some((x, j) => j !== i && x === next)) {
            toast(`${next} is already in the list.`, { type: 'error' });
            return (inp.value = list[i]);
          }
          list[i] = next;
          save();
        });
        return h('li', inp, readOnly ? null : h('button.icon-btn.sm', { type: 'button', 'aria-label': `Remove ${v}`, onClick: () => (list.splice(i, 1), save(), draw()) }, icon('x', 15)));
      }),
    );
  const add = h('input.input.sm', { type: 'text', placeholder: `Add ${title.toLowerCase().replace(/s$/, '')}`, 'aria-label': `Add to ${title}`, disabled: readOnly || null });
  add.addEventListener('keydown', (e) => {
    if (e.key !== 'Enter') return;
    e.preventDefault();
    const v = add.value.trim();
    if (!v || list.includes(v)) return;
    list.push(v);
    add.value = '';
    save();
    draw();
  });
  function save() {
    app.store.saveSettings({ [key]: list });
  }
  draw();
  return h('section.card.panel', h('div.card-head', h('h2.grow', title)), h('div.card-body', intro ? h('p.muted.form-intro', intro) : null, ul, readOnly ? null : h('div.edit-add', add, h('span.subtle.small', 'Press Enter to add'))));
}

function vehicles(readOnly) {
  const s = app.settings();
  // Statuses: label and color editable; ids stay stable so records keep them.
  let statuses = structuredClone(s.vehicleStatuses);
  const sl = h('ul.edit-list');
  const drawStatuses = () =>
    sl.replaceChildren(
      ...statuses.map((st, i) => {
        const inp = h('input.input.sm', { type: 'text', value: st.label, 'aria-label': `Status ${i + 1} name`, disabled: readOnly || null });
        inp.addEventListener('change', () => (inp.value.trim() ? ((st.label = inp.value.trim()), saveStatuses()) : (inp.value = st.label)));
        const color = h('select.select.sm', { 'aria-label': `Status ${i + 1} color`, disabled: readOnly || null }, STATUS_COLORS.map((c) => h('option', { value: c }, c[0].toUpperCase() + c.slice(1))));
        color.value = st.color;
        color.addEventListener('change', () => ((st.color = color.value), saveStatuses(), drawStatuses()));
        const used = app.store.all('vehicles').filter((v) => v.status === st.id).length;
        return h(
          'li',
          h(`span.dot-status.${st.color}`, { 'aria-hidden': 'true' }),
          inp,
          color,
          h('span.subtle.small.nowrap', `${used} vehicle${used === 1 ? '' : 's'}`),
          readOnly || used || statuses.length <= 1 ? h('span.icon-spacer') : h('button.icon-btn.sm', { type: 'button', 'aria-label': `Remove ${st.label}`, onClick: () => (statuses.splice(i, 1), saveStatuses(), drawStatuses()) }, icon('x', 15)),
        );
      }),
    );
  const saveStatuses = () => app.store.saveSettings({ vehicleStatuses: statuses });
  drawStatuses();
  const addStatus = h('button.btn.sm', { type: 'button', disabled: readOnly || null, onClick: () => (statuses.push({ id: newId(), label: 'New status', color: 'gray' }), saveStatuses(), drawStatuses()) }, icon('plus', 15), 'Add status');

  // Groups: renaming keeps the id; a group in use cannot be removed.
  let groups = structuredClone(s.groups || []);
  const gl = h('ul.edit-list');
  const drawGroups = () =>
    gl.replaceChildren(
      ...groups.map((g, i) => {
        const inp = h('input.input.sm', { type: 'text', value: g.name, 'aria-label': `Group ${i + 1}`, disabled: readOnly || null });
        inp.addEventListener('change', () => (inp.value.trim() ? ((g.name = inp.value.trim()), app.store.saveSettings({ groups })) : (inp.value = g.name)));
        const used = app.store.all('vehicles').filter((v) => v.groupId === g.id).length + app.store.all('contacts').filter((c) => c.groupId === g.id).length;
        return h('li', inp, h('span.subtle.small.nowrap', `${used} in use`), readOnly ? null : h('button.icon-btn.sm', { type: 'button', 'aria-label': `Remove ${g.name}`, onClick: async () => {
          if (used && !(await confirmDialog({ title: `Remove ${g.name}?`, message: `${used} vehicles and contacts are in this group. They will have no group.`, confirmLabel: 'Remove', danger: true }))) return;
          for (const v of app.store.all('vehicles').filter((x) => x.groupId === g.id)) app.store.patch('vehicles', v.id, { groupId: null });
          for (const c of app.store.all('contacts').filter((x) => x.groupId === g.id)) app.store.patch('contacts', c.id, { groupId: null });
          groups.splice(i, 1);
          app.store.saveSettings({ groups });
          drawGroups();
        } }, icon('x', 15)));
      }),
    );
  drawGroups();
  const addGroup = h('input.input.sm', { type: 'text', placeholder: 'Add a group, like a depot or department', 'aria-label': 'Add group', disabled: readOnly || null });
  addGroup.addEventListener('keydown', (e) => {
    if (e.key !== 'Enter' || !addGroup.value.trim()) return;
    e.preventDefault();
    groups.push({ id: newId(), name: addGroup.value.trim() });
    addGroup.value = '';
    app.store.saveSettings({ groups });
    drawGroups();
  });
  return h(
    'div.stack',
    h('section.card.panel', h('div.card-head', h('h2.grow', 'Vehicle statuses'), readOnly ? null : addStatus), h('div.card-body', h('p.muted.form-intro', 'Statuses in use cannot be removed. Rename them freely; vehicles keep their status.'), sl)),
    h('section.card.panel', h('div.card-head', h('h2.grow', 'Groups')), h('div.card-body', h('p.muted.form-intro', 'Group vehicles and people by depot, region, or department to filter lists and reports.'), gl, readOnly ? null : h('div.edit-add', addGroup, h('span.subtle.small', 'Press Enter to add')))),
    stringList('Vehicle types', 'vehicleTypes', null, readOnly),
    stringList('Fuel types', 'fuelTypes', null, readOnly),
  );
}

function lists(readOnly) {
  return h(
    'div.stack',
    stringList('Expense types', 'expenseTypes', 'Used on expense entries.', readOnly),
    stringList('Vehicle renewal types', 'vehicleRenewalTypes', 'Registration, insurance, and other dated obligations.', readOnly),
    stringList('Contact renewal types', 'contactRenewalTypes', 'Licenses and certifications people need to keep current.', readOnly),
    stringList('Service task categories', 'serviceCategories', null, readOnly),
    stringList('Part categories', 'partCategories', null, readOnly),
    stringList('Inventory locations', 'partLocations', 'Shops or storerooms where parts are kept.', readOnly),
  );
}

function appearance() {
  return h(
    'section.card.panel',
    h('div.card-head', h('h2.grow', 'Appearance')),
    h(
      'div.card-body.stack',
      h('p.muted', 'Choose a theme for this device. System follows your operating system setting.'),
      segmented({
        label: 'Theme',
        value: getThemeMode(),
        items: [
          { value: 'system', label: 'System', icon: 'monitor' },
          { value: 'light', label: 'Light', icon: 'sun' },
          { value: 'dark', label: 'Dark', icon: 'moon' },
        ],
        onChange: (v) => setThemeMode(v),
      }),
    ),
  );
}

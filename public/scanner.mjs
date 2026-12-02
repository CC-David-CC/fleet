function element(tag, text) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  return node;
}

function field(label, control) {
  const wrapper = element('label', label + ' ');
  wrapper.style.display = 'block';
  wrapper.append(control);
  return wrapper;
}

function input(type, name) {
  const node = element('input');
  node.type = type;
  node.name = name;
  node.required = true;
  return node;
}

export function installScanner(studio, context, signal) {
  const launch = element('button', 'Loading scans');
  launch.type = 'button';
  studio.element.querySelector('.binary-studio-tools').append(launch);
  launch.addEventListener('click', open, { signal });

  function open() {
    if (studio.element.querySelector('.fleet-scanner')) return;
    const dialog = element('dialog');
    const body = element('section');
    const status = element('p');
    const close = element('button', 'Close');
    dialog.className = 'fleet-scanner';
    dialog.style.cssText = 'width:min(36rem,90vw);max-height:85dvh;overflow:auto;overflow-wrap:anywhere';
    dialog.setAttribute('aria-label', 'Loading scans');
    status.setAttribute('role', 'status');
    dialog.append(element('h2', 'Loading scans'), body, status, close);
    studio.element.append(dialog);
    dialog.showModal();

    const end = () => dialog.close();
    close.onclick = end;
    signal.addEventListener('abort', end, { once: true });
    dialog.addEventListener('close', () => {
      signal.removeEventListener('abort', end);
      dialog.remove();
      launch.focus();
    }, { once: true });

    const business = element('select');
    business.name = 'business';
    const records = element('div');
    let busy = false;

    function checkSession() {
      if (signal.aborted || !dialog.open || !context.valid()) throw new DOMException('Session ended', 'AbortError');
    }

    function binding() {
      const file = studio.inspect();
      if (file.dirty || !(file.project || file.path) || !file.acceptedRevision) throw Error('Save or reopen a Fleet project first.');
      const source = file.project ? {project:file.project} : {path:file.path};
      return { business: business.value, ...source, revision: file.acceptedRevision };
    }

    async function request(operation, fields = {}) {
      checkSession();
      const result = await context.files.request(operation, { resource: 'fleet', ...fields });
      checkSession();
      return result;
    }

    async function run(work) {
      if (busy) return;
      busy = true;
      body.inert = true;
      status.textContent = '';
      try {
        await work();
      } catch (error) {
        if (dialog.open && error.name !== 'AbortError') {
          status.textContent = error.status === 403 ? 'Access refused for this business or project.'
            : error.status === 409 ? 'Refresh the scans or reopen the saved project. Revoke an active assignment before replacing it.'
              : error.message;
        }
      } finally {
        busy = false;
        body.inert = false;
      }
    }

    function onClick(label, work) {
      const button = element('button', label);
      button.type = 'button';
      button.onclick = () => run(work);
      return button;
    }

    async function load() {
      const { stops, assignments } = await request('scan-options', binding());
      records.replaceChildren();
      const available = stops.filter(stop => stop.ready);
      if (available.length) records.append(assignForm(available));
      else records.append(element('p', 'Save a planned delivery stop to assign a scanner.'));

      if (assignments.length) {
        const list = element('ul');
        for (const a of assignments) {
          const state = a.recordedAt ? 'Scanned ' + a.recordedAt : a.revoked ? 'Revoked' :
            !a.currentStop ? 'Stop changed' : Date.parse(a.expires) <= Date.now() ? 'Expired' : 'Expires ' + a.expires;
          const row = element('li', [a.order, a.barcode, state, a.scanner, 'Assignment ' + a.assignment].join(' · '));
          if (!a.revoked) row.append(onClick('Revoke scanner', async () => {
            await request('scan-revoke', { ...binding(), assignment: a.assignment });
            await load();
            status.textContent = 'Scanner revoked.';
          }));
          list.append(row);
        }
        records.append(list);
      }
    }

    function assignForm(stops) {
      const stop = element('select');
      stop.name = 'stop';
      stops.forEach((s, i) => stop.add(new Option([s.order, s.destination, s.date].join(' · '), String(i))));
      const scanner = input('text', 'scanner');
      const barcode = input('text', 'barcode');
      barcode.pattern = '[A-Za-z0-9._:\\-]{1,96}';
      const minutes = input('number', 'minutes');
      minutes.min = 1;
      minutes.max = 1440;
      minutes.value = 60;
      const form = element('form');
      const submit = element('button', 'Assign scanner');
      submit.type = 'submit';
      form.append(field('Delivery stop', stop), field('Scanner account ID', scanner),
        field('Package barcode', barcode), field('Access minutes', minutes), submit);
      form.onsubmit = event => {
        event.preventDefault();
        run(async () => {
          const selected = stops[Number(stop.value)];
          const result = await request('scan-assign', { ...binding(), depot: selected.depot, stop: selected.identity,
            scanner: scanner.value.trim(), barcode: barcode.value.trim(), minutes: Number(minutes.value), previous: null });
          await load();
          status.textContent = 'Scanner assigned. Business ' + business.value + ' · Assignment ' + result.assignment;
        });
      };
      return form;
    }

    business.onchange = () => run(load);
    run(async () => {
      const { businesses } = await request('team-list');
      for (const team of businesses.filter(b => b.role === 'manager')) business.add(new Option(team.name, team.id));
      if (!business.options.length) {
        body.append(element('p', 'Create or choose a managed business in Team projects.'));
        return;
      }
      body.append(field('Business', business), onClick('Refresh scans', load), records);
      await load();
    });
  }
}

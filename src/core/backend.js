/**
 * Storage backends. The store only talks to this interface:
 *
 *   loadMeta()                  -> { [bucket]: version }
 *   loadBucket(bucket)          -> record[]
 *   loadSettings()              -> object | null
 *   putRecords(bucket, records) -> void
 *   deleteRecords(bucket, ids)  -> void
 *   saveSettings(settings)      -> void
 *   bumpVersions(buckets)       -> { [bucket]: version } (whole map)
 *   nextNumber(kind, atLeast)   -> integer, atomically increasing, >= atLeast
 *
 * In-memory backend for Fleet projects and tests. Several stores can
 * share one instance to simulate two devices on the same account. Seed
 * records are given per collection and placed into buckets here.
 */
export function createMemoryBackend(seed = {}, { bucketOf = (c) => c } = {}) {
  const data = new Map(); // bucket -> Map(id -> record)
  let settings = seed.settings ? structuredClone(seed.settings) : null;
  const meta = {};
  const seq = {};
  const bucket = (name) => {
    if (!data.has(name)) data.set(name, new Map());
    return data.get(name);
  };
  for (const [coll, records] of Object.entries(seed.collections || {})) {
    for (const r of records) {
      const b = bucketOf(coll, r);
      bucket(b).set(r.id, structuredClone(r));
      meta[b] = 1;
    }
  }
  if (settings) meta.settings = 1;
  let failing = false;
  const calls = [];
  const guard = (op, arg) => {
    calls.push([op, arg]);
    if (failing) throw Object.assign(new Error('offline'), { code: 'network' });
  };
  return {
    kind: 'memory',
    calls,
    setFailing(v) {
      failing = v;
    },
    peek(name) {
      return [...bucket(name).values()];
    },
    buckets() {
      return [...data.keys()].filter((k) => data.get(k).size);
    },
    async loadMeta() {
      guard('loadMeta');
      return { ...meta };
    },
    async loadBucket(name) {
      guard('loadBucket', name);
      return [...bucket(name).values()].map((r) => structuredClone(r));
    },
    async loadSettings() {
      guard('loadSettings');
      return settings ? structuredClone(settings) : null;
    },
    async putRecords(name, records) {
      guard('putRecords', name);
      for (const r of records) bucket(name).set(r.id, structuredClone(r));
    },
    async deleteRecords(name, ids) {
      guard('deleteRecords', name);
      for (const id of ids) bucket(name).delete(id);
    },
    async saveSettings(s) {
      guard('saveSettings');
      settings = structuredClone(s);
    },
    async bumpVersions(names) {
      guard('bumpVersions', names);
      for (const n of names) meta[n] = (meta[n] || 0) + 1;
      return { ...meta };
    },
    async nextNumber(kind, atLeast = 1) {
      guard('nextNumber', kind);
      seq[kind] = Math.max((seq[kind] || 0) + 1, atLeast);
      return seq[kind];
    },
  };
}

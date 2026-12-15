// Pickup codes saved on the device that made the booking.
//
// The public phone lookup (get_reservations_by_phone) no longer returns
// pickup codes or reservation ids: anyone can call it with any number,
// and the code or the QR (which encodes the id) is enough to collect
// the food. So the code is shown from where it is safe to show it:
// the browser that made the booking keeps a copy here, and the lookup
// and account views fill codes in from it.
//
// If someone loses the device too, the vendor can find their booking
// by phone number in the vendor dashboard and check the name.
//
// Lookup rows carry no id, so a saved entry is matched to a row by
// created_at (to the millisecond) plus item_name. Both come from the
// same reservations row, so they line up exactly.

const KEY = 'sufra_saved_pickups';
const MAX_ENTRIES = 30;
// Keep an entry for two days after its pickup window ends, then drop it.
const KEEP_AFTER_END_MS = 2 * 24 * 60 * 60 * 1000;

function readAll(){
  try{
    const raw = localStorage.getItem(KEY);
    const list = raw ? JSON.parse(raw) : [];
    return Array.isArray(list) ? list : [];
  }catch{
    return []; // storage blocked or corrupted: behave as if nothing is saved
  }
}

function writeAll(list){
  try{
    localStorage.setItem(KEY, JSON.stringify(list));
  }catch{
    // private mode / storage full: the booking itself already succeeded,
    // so losing the saved copy is not worth surfacing as an error
  }
}

function prune(list){
  const now = Date.now();
  return list
    .filter(e => e && e.id && e.pickup_code)
    .filter(e => {
      const end = Date.parse(e.pickup_end);
      return Number.isNaN(end) || end + KEEP_AFTER_END_MS > now;
    })
    .slice(0, MAX_ENTRIES);
}

function matchKey(row){
  const t = Date.parse(row.created_at);
  if(Number.isNaN(t) || !row.item_name) return null;
  return `${t}|${row.item_name}`;
}

export const SavedPickups = {
  // Call with the reservation row create_reservation_safe returned.
  save(reservation){
    if(!reservation || !reservation.id || !reservation.pickup_code) return;
    const entry = {
      id: reservation.id,
      pickup_code: reservation.pickup_code,
      item_name: reservation.item_name,
      vendor_name: reservation.vendor_name,
      quantity: reservation.quantity,
      pickup_start: reservation.pickup_start,
      pickup_end: reservation.pickup_end,
      created_at: reservation.created_at
    };
    const rest = readAll().filter(e => e.id !== entry.id);
    writeAll(prune([entry, ...rest]));
  },

  // Returns the saved { id, pickup_code, ... } for a lookup or history
  // row, or null when this device didn't make that booking.
  find(row){
    if(!row) return null;
    const list = prune(readAll());
    if(row.id){
      const byId = list.find(e => e.id === row.id);
      if(byId) return byId;
    }
    const key = matchKey(row);
    if(!key) return null;
    return list.find(e => matchKey(e) === key) || null;
  }
};

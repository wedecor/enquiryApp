// Usage (credentials: gcloud ADC or GOOGLE_APPLICATION_CREDENTIALS, see scripts/lib/adminApp.mjs):
//   export ADMIN_UID="your_uid"
//   node scripts/smoke_notify.mjs

import { FieldValue } from 'firebase-admin/firestore';
import { adminDb } from './lib/adminApp.mjs';

if (!process.env.ADMIN_UID) {
  console.error('❌ Set ADMIN_UID to the uid that should receive the push');
  process.exit(1);
}

const db = adminDb();

const uid = process.env.ADMIN_UID;
const ref = db.collection('enquiries').doc();
await ref.set({
  assignedTo: uid,
  customerName: 'Test Customer',
  eventStatus: 'new',
  paymentStatus: 'pending',
  createdAt: FieldValue.serverTimestamp(),
});
console.log('✅ Created test enquiry:', ref.id);

await new Promise(r => setTimeout(r, 2000));

await ref.update({
  eventStatus: 'in_progress',
  paymentStatus: 'paid',
  updatedAt: FieldValue.serverTimestamp(),
});
console.log('🔔 Updated enquiry to trigger notification');

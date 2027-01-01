/**
 * Firestore security rules for the 2.0.60 enquiry / contact / reminder writes.
 * Needs the Firestore emulator (`npm run test:emulator`); skipped otherwise.
 */
import { describe, it, before, after, beforeEach } from "node:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
  type RulesTestEnvironment,
} from "@firebase/rules-unit-testing";
import { deleteApp, initializeApp, type FirebaseApp } from "firebase/app";
import {
  connectFirestoreEmulator,
  deleteDoc,
  doc,
  getFirestore,
  serverTimestamp,
  setDoc,
  Timestamp,
  updateDoc,
  writeBatch,
  type Firestore,
} from "firebase/firestore";
import { clearEmulator, hasEmulator, seedUsers, testDb } from "./helpers";

const ADMIN = "admin1";
const STAFF = "staff1";
const OTHER = "staff2";
const INACTIVE = "staffOff";
const PHONE = "9000000001";
const DAY_MS = 24 * 60 * 60 * 1000;
const PROJECT_ID = "demo-functions-test";

function rulesFile(): string {
  const candidates = [
    resolve(__dirname, "../../../firestore.rules"),
    resolve(process.cwd(), "../firestore.rules"),
    resolve(process.cwd(), "firestore.rules"),
  ];
  for (const path of candidates) {
    try {
      readFileSync(path);
      return path;
    } catch {
      // try the next location
    }
  }
  throw new Error("firestore.rules not found");
}

function emulatorTarget(): { host: string; port: number } {
  const raw = process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8080";
  const [host, port] = raw.split(":");
  return { host, port: Number(port) };
}

function daysFromNow(days: number): Date {
  return new Date(Date.now() + days * DAY_MS);
}

function staffCreate(uid: string, extra: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    customerName: "Priya Rao",
    customerPhone: PHONE,
    customerEmail: "priya@example.com",
    phoneNormalized: PHONE,
    customerNameLower: "priya rao",
    textIndex: ["priya", "rao"],
    eventType: "wedding",
    eventTypeValue: "wedding",
    eventTypeLabel: "Wedding",
    eventDate: Timestamp.fromDate(daysFromNow(20)),
    eventLocation: "Whitefield",
    locationArea: "Whitefield",
    statusValue: "new",
    statusLabel: "New",
    assignedTo: uid,
    createdBy: uid,
    createdAt: serverTimestamp(),
    updatedAt: serverTimestamp(),
    priority: "medium",
    priorityValue: "medium",
    source: "phone",
    sourceValue: "phone",
    guestCount: 80,
    notes: "Needs mandap",
    ...extra,
  };
}

function inTalksStamps(uid: string): Record<string, unknown> {
  return {
    statusValue: "in_talks",
    inTalksAt: serverTimestamp(),
    statusUpdatedAt: serverTimestamp(),
    statusUpdatedBy: uid,
    firstContactAt: serverTimestamp(),
    lastContactAt: serverTimestamp(),
    contactCount: 1,
    firstContactEstimated: false,
  };
}

function callbackFields(uid: string, dueAt: Date): Record<string, unknown> {
  return {
    followUpDueAt: Timestamp.fromDate(dueAt),
    followUpSeq: 1,
    followUpReason: "callback",
    followUpScheduledBy: uid,
  };
}

function sentReminder(uid: string, extra: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    enquiryId: "e-staff",
    phoneNormalized: PHONE,
    customerName: "Priya Rao",
    customerPhone: PHONE,
    occasionKind: "birthday",
    occasionDate: Timestamp.fromDate(daysFromNow(10)),
    nth: 1,
    person: "Priya",
    eventTypeLabel: "Birthday",
    assignedTo: STAFF,
    pastCustomer: true,
    status: "sent",
    createdAt: serverTimestamp(),
    sentAt: serverTimestamp(),
    sentBy: uid,
    ...extra,
  };
}

describe("firestore rules (emulator)", { skip: !hasEmulator }, () => {
  let testEnv: RulesTestEnvironment;
  const apps: FirebaseApp[] = [];
  const { host, port } = emulatorTarget();

  before(async () => {
    testEnv = await initializeTestEnvironment({
      projectId: PROJECT_ID,
      firestore: {
        rules: readFileSync(rulesFile(), "utf8"),
        host,
        port,
      },
    });
  });

  after(async () => {
    await Promise.all(apps.map((app) => deleteApp(app)));
    await testEnv.cleanup();
  });

  beforeEach(async () => {
    await testEnv.clearFirestore();
    await clearEmulator();
    const db = testDb();
    await seedUsers(db);
    await db.collection("enquiries").doc("e-staff").set({
      customerName: "Priya Rao",
      customerPhone: PHONE,
      phoneNormalized: PHONE,
      eventType: "wedding",
      eventDate: daysFromNow(20),
      eventLocation: "Whitefield",
      statusValue: "new",
      assignedTo: STAFF,
      createdBy: STAFF,
      followUpDueAt: daysFromNow(2),
      followUpSeq: 1,
      followUpReason: "callback",
      followUpScheduledBy: STAFF,
      followUpNotifiedStage: null,
    });
    await db.collection("enquiries").doc("e-other").set({
      customerName: "Asha Das",
      customerPhone: "9000000002",
      phoneNormalized: "9000000002",
      eventType: "wedding",
      eventDate: daysFromNow(20),
      eventLocation: "Whitefield",
      statusValue: "new",
      assignedTo: OTHER,
      createdBy: OTHER,
    });
  });

  function clientDb(uid: string): Firestore {
    const app = initializeApp({ projectId: PROJECT_ID }, `rules-${uid}-${apps.length}-${Math.random()}`);
    apps.push(app);
    const db = getFirestore(app);
    connectFirestoreEmulator(db, host, port, {
      mockUserToken: { sub: uid, user_id: uid },
    });
    return db;
  }

  function staffDb(): Firestore {
    return clientDb(STAFF);
  }

  describe("staff creating an enquiry", () => {
    it("allows a self-assigned New enquiry with server timestamps", async () => {
      await assertSucceeds(setDoc(doc(staffDb(), "enquiries", "new-1"), staffCreate(STAFF)));
    });

    it("allows In Talks with stamps, in one batch with its contact", async () => {
      const db = staffDb();
      const enquiry = doc(db, "enquiries", "talks-1");
      const batch = writeBatch(db);
      batch.set(enquiry, staffCreate(STAFF, inTalksStamps(STAFF)));
      batch.set(doc(enquiry, "contacts", "c1"), {
        type: "call",
        at: serverTimestamp(),
        by: STAFF,
      });
      await assertSucceeds(batch.commit());
    });

    it("allows New with a valid future callback", async () => {
      await assertSucceeds(
        setDoc(doc(staffDb(), "enquiries", "cb-1"), staffCreate(STAFF, callbackFields(STAFF, daysFromNow(3)))),
      );
    });

    it("allows eventDate null", async () => {
      await assertSucceeds(setDoc(doc(staffDb(), "enquiries", "undecided-1"), staffCreate(STAFF, { eventDate: null })));
    });

    it("denies status approved", async () => {
      await assertFails(setDoc(doc(staffDb(), "enquiries", "bad-approved"), staffCreate(STAFF, { statusValue: "approved" })));
    });

    it("denies assigning to someone else", async () => {
      await assertFails(setDoc(doc(staffDb(), "enquiries", "bad-assignee"), staffCreate(STAFF, { assignedTo: OTHER })));
    });

    it("denies any money field", async () => {
      await assertFails(setDoc(doc(staffDb(), "enquiries", "bad-money"), staffCreate(STAFF, { totalCost: 50000 })));
    });

    it("denies In Talks without stamps", async () => {
      await assertFails(setDoc(doc(staffDb(), "enquiries", "bad-talks"), staffCreate(STAFF, { statusValue: "in_talks" })));
    });

    it("denies In Talks when statusUpdatedBy is someone else", async () => {
      await assertFails(
        setDoc(
          doc(staffDb(), "enquiries", "bad-talks-by"),
          staffCreate(STAFF, { ...inTalksStamps(STAFF), statusUpdatedBy: OTHER }),
        ),
      );
    });

    it("denies a callback in the past", async () => {
      await assertFails(
        setDoc(doc(staffDb(), "enquiries", "bad-cb-past"), staffCreate(STAFF, callbackFields(STAFF, daysFromNow(-1)))),
      );
    });

    it("denies a callback more than 400 days away", async () => {
      await assertFails(
        setDoc(doc(staffDb(), "enquiries", "bad-cb-far"), staffCreate(STAFF, callbackFields(STAFF, daysFromNow(401)))),
      );
    });

    it("denies a callback scheduled by someone else", async () => {
      await assertFails(
        setDoc(
          doc(staffDb(), "enquiries", "bad-cb-by"),
          staffCreate(STAFF, { ...callbackFields(STAFF, daysFromNow(3)), followUpScheduledBy: OTHER }),
        ),
      );
    });

    it("denies an inactive user", async () => {
      await assertFails(setDoc(doc(clientDb(INACTIVE), "enquiries", "bad-inactive"), staffCreate(INACTIVE)));
    });
  });

  describe("contacts", () => {
    it("allows the assignee to log no_answer", async () => {
      await assertSucceeds(
        setDoc(doc(staffDb(), "enquiries", "e-staff", "contacts", "na1"), {
          type: "no_answer",
          at: serverTimestamp(),
          by: STAFF,
        }),
      );
    });

    it("denies an unknown contact type", async () => {
      await assertFails(
        setDoc(doc(staffDb(), "enquiries", "e-staff", "contacts", "bad-type"), {
          type: "sms",
          at: serverTimestamp(),
          by: STAFF,
        }),
      );
    });

    it("denies a contact logged as someone else", async () => {
      await assertFails(
        setDoc(doc(staffDb(), "enquiries", "e-staff", "contacts", "bad-by"), {
          type: "no_answer",
          at: serverTimestamp(),
          by: OTHER,
        }),
      );
    });
  });

  describe("reminders", () => {
    const reminderId = `${PHONE}_birthday_2027`;

    it("allows staff to create a sent reminder for their own enquiry", async () => {
      await assertSucceeds(setDoc(doc(staffDb(), "reminders", reminderId), sentReminder(STAFF)));
    });

    it("denies creating a pending reminder", async () => {
      await assertFails(setDoc(doc(staffDb(), "reminders", reminderId), sentReminder(STAFF, { status: "pending" })));
    });

    it("denies a reminder for an enquiry assigned to someone else", async () => {
      await assertFails(
        setDoc(
          doc(staffDb(), "reminders", "9000000002_birthday_2027"),
          sentReminder(STAFF, {
            enquiryId: "e-other",
            phoneNormalized: "9000000002",
            customerPhone: "9000000002",
            assignedTo: OTHER,
          }),
        ),
      );
    });

    it("denies a phone that does not match the enquiry", async () => {
      await assertFails(
        setDoc(
          doc(staffDb(), "reminders", "9000000099_birthday_2027"),
          sentReminder(STAFF, { phoneNormalized: "9000000099", customerPhone: "9000000099" }),
        ),
      );
    });

    it("denies a doc id that does not match phone and kind", async () => {
      await assertFails(setDoc(doc(staffDb(), "reminders", `${PHONE}_birthday_1999_extra`), sentReminder(STAFF)));
    });

    it("denies an occasion more than 40 days away", async () => {
      await assertFails(
        setDoc(
          doc(staffDb(), "reminders", reminderId),
          sentReminder(STAFF, { occasionDate: Timestamp.fromDate(daysFromNow(41)) }),
        ),
      );
    });

    it("denies sentBy someone else", async () => {
      await assertFails(setDoc(doc(staffDb(), "reminders", reminderId), sentReminder(STAFF, { sentBy: OTHER })));
    });

    it("denies any client delete", async () => {
      await testDb().collection("reminders").doc(reminderId).set({
        enquiryId: "e-staff",
        phoneNormalized: PHONE,
        customerName: "Priya Rao",
        customerPhone: PHONE,
        occasionKind: "birthday",
        occasionDate: daysFromNow(10),
        nth: 1,
        person: "Priya",
        eventTypeLabel: "Birthday",
        assignedTo: STAFF,
        pastCustomer: true,
        status: "sent",
        createdAt: new Date(),
        sentAt: new Date(),
        sentBy: STAFF,
      });
      await assertFails(deleteDoc(doc(staffDb(), "reminders", reminderId)));
      await assertFails(deleteDoc(doc(clientDb(ADMIN), "reminders", reminderId)));
    });
  });

  describe("older app versions", () => {
    it("allows staff create with status new plus the old contact stamps", async () => {
      await assertSucceeds(
        setDoc(
          doc(staffDb(), "enquiries", "old-spoke"),
          staffCreate(STAFF, {
            firstContactAt: serverTimestamp(),
            lastContactAt: serverTimestamp(),
            contactCount: 1,
            firstContactEstimated: false,
          }),
        ),
      );
    });

    it("allows a normal staff edit", async () => {
      await assertSucceeds(
        updateDoc(doc(staffDb(), "enquiries", "e-staff"), {
          customerName: "Priya Sharma",
          updatedAt: serverTimestamp(),
          updatedBy: STAFF,
        }),
      );
    });

    it("allows a status change from New to In Talks", async () => {
      const db = staffDb();
      const enquiry = doc(db, "enquiries", "e-staff");
      const batch = writeBatch(db);
      batch.update(enquiry, {
        statusValue: "in_talks",
        statusUpdatedAt: serverTimestamp(),
        statusUpdatedBy: STAFF,
        inTalksAt: serverTimestamp(),
        firstContactAt: serverTimestamp(),
        lastContactAt: serverTimestamp(),
        contactCount: 1,
        firstContactEstimated: false,
        updatedAt: serverTimestamp(),
        updatedBy: STAFF,
      });
      batch.set(doc(enquiry, "contacts", "manual-1"), {
        type: "manual",
        at: serverTimestamp(),
        by: STAFF,
      });
      await assertSucceeds(batch.commit());
    });

    it("allows completing a callback", async () => {
      await assertSucceeds(
        updateDoc(doc(staffDb(), "enquiries", "e-staff"), {
          followUpDueAt: null,
          followUpSeq: 2,
          followUpNotifiedStage: null,
          followUpLastCompletedAt: serverTimestamp(),
          followUpLastCompletedBy: STAFF,
          updatedAt: serverTimestamp(),
          updatedBy: STAFF,
        }),
      );
    });

    it("allows rescheduling a callback", async () => {
      await assertSucceeds(
        updateDoc(doc(staffDb(), "enquiries", "e-staff"), {
          followUpDueAt: Timestamp.fromDate(daysFromNow(5)),
          followUpSeq: 2,
          followUpNotifiedStage: null,
          followUpReason: "callback",
          followUpScheduledBy: STAFF,
          updatedAt: serverTimestamp(),
          updatedBy: STAFF,
        }),
      );
    });
  });
});

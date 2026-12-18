/* eslint-disable require-jsdoc, max-len */
// Synthetic data for local visual QA only.
if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("Local emulator required");
const admin = require("firebase-admin");
admin.initializeApp({projectId: "demo-milecatch-travel"});
(async () => {
  await admin.firestore().doc("publicTrips/qa-public-trip").set({id: "qa-public-trip", uid: "qa-traveler", title: "가족과 함께한 스위스", authorName: "샘플 여행자", year: 2025, month: 7, precision: "month", state: "completed", cover: "summer", countryIds: ["ch"], photos: [], isHidden: false,
    stops: [{id: "zurich", countryId: "ch", countryName: "스위스", name: "취리히", lat: 47.3769, lng: 8.5417}, {id: "interlaken", countryId: "ch", countryName: "스위스", name: "인터라켄", lat: 46.6863, lng: 7.8632}],
    memo: "천천히 걸으며 풍경을 오래 바라봤던 여행.", airline: "대한항공", publishedAt: admin.firestore.FieldValue.serverTimestamp()});
  console.log("Local sample ready: /trips/qa-public-trip");
  await admin.app().delete();
})().catch((e) => {
  console.error(e.message); process.exitCode = 1;
});

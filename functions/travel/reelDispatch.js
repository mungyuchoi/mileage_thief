/* eslint-disable require-jsdoc, max-len */
"use strict";
const admin = require("firebase-admin");

// No URL, user identifier or token is sent to the Cloud Run control plane.
async function dispatch(id) {
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(id)) throw Error("Invalid job");
  const credential = admin.app().options.credential;
  const access = await credential.getAccessToken();
  const resource = "projects/mileagethief/locations/asia-northeast3/jobs/travel-reel";
  const response = await fetch("https://run.googleapis.com/v2/" + resource + ":run", {
    method: "POST", redirect: "error", signal: AbortSignal.timeout(25000),
    headers: {"authorization": "Bearer " + access.access_token, "Content-Type": "application/json"},
    body: JSON.stringify({overrides: {containerOverrides: [{name: "renderer", env: [{name: "REEL_JOB_ID", value: id}]}]}}),
  });
  if (!response.ok) {
    console.error("travel-reel dispatch", response.status);
    throw Error("Cloud Run unavailable");
  }
  const operation = await response.json();
  if (!operation.name || operation.error) throw Error("Cloud Run job rejected");
}
module.exports = {dispatch};

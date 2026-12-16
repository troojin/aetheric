
"use strict";
const by = id => document.getElementById(id);
const form = by("sign-form"), file = by("ipa"), status = by("status"), progress = by("progress");
const codeForm = by("code-form"), code = by("code");
const linkProgress = by("link-progress");
const signingProgress = by("signing-progress");
const pairHelp = by("pair-help");
const installerSteps = by("installer-steps");
const appName = document.title;
const customLogo = document.querySelector(".app-logo");
if (customLogo) {
  const useDefaultLogo = () => {
    const icon = document.createElement("span");
    icon.className = "app-icon";
    icon.setAttribute("aria-hidden", "true");
    customLogo.replaceWith(icon);
  };
  if (customLogo.complete && !customLogo.naturalWidth) useDefaultLogo();
  else customLogo.addEventListener("error", useDefaultLogo, {once: true});
}
const connectionStatus = by("connection-status");
const copyDiagnostics = by("copy-diagnostics");
const recoveryDialog = by("recovery-dialog");
const browserEvents = [];
let challenge = null, submitting = false, startingSigner = false, verifying = false, userMessage = "";
let signingActive = false, serverBusy = false, repair = false;
let signedIn = "";
let linking = false, sendingLink = false, linkRequestError = "";
let pollTimer, polling = false, statusRead = 0, statusFailures = 0;
let activeStatusRequest, statusRequestStarted, resumeStatusPoll = false, probingHealth = false;
let lastServerError = "", renderFailed = false;
let lastSigningStage = 0;
let lastPackingPercent = null;
let activeStep, vpnReady = null, remotePairingReady = null, pairingReady = null, developerMode = null;
let pairingSaved = false;
let localNetwork = null;
let lastConnectionDiagnostics = "";
let lastResultId = null, autoInstall = null;
let activeTab = "sign", openInstallAfterSetup = true, libraryRead = 0, libraryPending = false;
let libraryActionError = "", libraryCompletion = "", pendingAuthorizedAction = null, pendingDeletion = null;
let dedicatedMode = false, currentRelease = null, releaseRead = 0, releaseLoading = false, releaseError = "";
let savedApps = [], libraryError = "";
const libraryActions = [];
const dayMilliseconds = 86400000;

const player = by("keep-awake");

// a-Shell keeps running in the background only while it plays sound, as Open Minis did, so a silent loop
// starts on the first tap and again on every long operation in case iOS stopped it.
function keepAwake() {
  if (!player.paused) return;
  try { if (navigator.audioSession) navigator.audioSession.type = "playback"; } catch (_) {}
  player.play().catch(() => recordBrowser("background audio refused"));
}

function keepAwakeOnFirstTap(event) {
  if (!event.isTrusted) return;
  document.removeEventListener("click", keepAwakeOnFirstTap, true);
  document.removeEventListener("keydown", keepAwakeOnFirstTap, true);
  keepAwake();
}

document.addEventListener("click", keepAwakeOnFirstTap, true);
document.addEventListener("keydown", keepAwakeOnFirstTap, true);
for (const event of ["playing", "stalled", "waiting"]) player.addEventListener(event, () => recordBrowser("background audio " + event));
player.addEventListener("error", () => recordBrowser("background audio error " + (player.error ? player.error.code : "unknown")));
// iOS pauses it for calls and other apps' sound; once started by a tap it may be resumed without one.
player.addEventListener("pause", () => {
  recordBrowser("background audio paused");
  player.play().catch(() => recordBrowser("background audio could not resume"));
});

function setStatus(message, error = false) {
  if (status.textContent !== message) status.textContent = message;
  status.toggleAttribute("data-error", error);
}

function setDeviceStatus(message, error = false) {
  const notice = by("device-status");
  notice.textContent = message;
  notice.toggleAttribute("data-error", error);
}

function showLinkActivity(locked = false) {
  const active = linking || sendingLink;
  linkProgress.hidden = !active || statusFailures >= 3;
  by("link-device").disabled = locked || active;
  by("link-device").textContent = active ? "Pairing…" : repair ? "Pair device again" : "Pair device";
}

function localDeviceReady() {
  return vpnReady === true && remotePairingReady === true && pairingReady === true && developerMode !== false;
}

function readyToUpload() {
  return !!signedIn && !linking && !sendingLink && localDeviceReady();
}

function showStep(next) {
  if (next === activeStep) return;
  const previous = activeStep;
  for (const panel of installerSteps.querySelectorAll(".step-panel")) {
    panel.hidden = panel.id !== next || (dedicatedMode && next === "ipa-step");
    panel.classList.toggle("is-entering", !panel.hidden && !!previous);
  }
  const indicator = by("step-indicator");
  const items = Array.from(indicator.querySelectorAll("[data-stage]"));
  const activeIndex = items.findIndex(item => item.dataset.stage === next);
  for (const [index, item] of items.entries()) {
    if (item.dataset.stage === next) item.setAttribute("aria-current", "step");
    else item.removeAttribute("aria-current");
    item.toggleAttribute("data-complete", index < activeIndex);
  }
  activeStep = next;
  status.hidden = ["vpn-step", "local-network-step", "device-step", "developer-step"].includes(next);
  if (previous && activeTab === "sign") by(next).querySelector("h1").focus({preventScroll: true});
}

function showInstallerStep() {
  const discoveryDisabled = localNetwork === "disabled";
  const permissionDenied = localNetwork === "authorization_denied";
  if (vpnReady === true && (discoveryDisabled || permissionDenied) &&
      (remotePairingReady !== true || pairingReady !== true)) {
    const title = discoveryDisabled ? "Turn on Local Discovery" : "Allow Local Network access";
    const hint = discoveryDisabled ? "Checking Local Discovery" : "Checking Local Network access";
    if (by("local-network-title").textContent !== title) by("local-network-title").textContent = title;
    if (by("local-network-status").textContent !== hint) by("local-network-status").textContent = hint;
    by("local-network-permission-help").hidden = !permissionDenied;
    by("local-network-discovery-help").hidden = !discoveryDisabled;
    showStep("local-network-step");
    return;
  }
  const needsDeveloperCheck = !linking && !sendingLink && (developerMode === false ||
    (remotePairingReady === false && pairingSaved));
  if (vpnReady !== true || (!needsDeveloperCheck && pairingReady === null && !linking && !sendingLink)) {
    const waitingForVpn = vpnReady === false;
    const checkingPairing = vpnReady === true;
    const title = waitingForVpn ? "Turn on WireGuard" : checkingPairing ? "Checking device setup…" : "Checking the VPN…";
    const hint = waitingForVpn ? "Waiting for the WireGuard tunnel" : checkingPairing ? "Checking this device" : "Checking connection";
    if (by("vpn-title").textContent !== title) by("vpn-title").textContent = title;
    if (by("vpn-status").textContent !== hint) by("vpn-status").textContent = hint;
    by("vpn-instructions").hidden = !waitingForVpn;
    by("vpn-download").hidden = !waitingForVpn;
    by("vpn-developer-help").hidden = !waitingForVpn;
    showStep("vpn-step");
  } else if (needsDeveloperCheck) {
    const developerModeOff = developerMode === false;
    const title = developerModeOff ? "Turn on Developer Mode" : "Waiting for Remote Pairing";
    const hint = developerModeOff ? "Waiting for Developer Mode" : "Checking Remote Pairing";
    if (by("developer-title").textContent !== title) by("developer-title").textContent = title;
    if (by("developer-status").textContent !== hint) by("developer-status").textContent = hint;
    by("developer-mode-help").hidden = !developerModeOff;
    by("remote-pairing-help").hidden = developerModeOff;
    by("remote-pairing-diagnostics").hidden = developerModeOff;
    by("developer-local-network-help").hidden = developerModeOff || localNetwork !== null;
    by("pairing-recovery").hidden = !pairingSaved || remotePairingReady !== false;
    by("pairing-recovery-help").hidden = by("pairing-recovery").hidden;
    showStep("developer-step");
    by("step-indicator").querySelector('[data-stage="device-step"]').toggleAttribute("data-complete", pairingReady === true);
  } else if (pairingReady !== true || linking || sendingLink) {
    showStep("device-step");
  } else {
    showStep(signedIn ? "ipa-step" : "apple-step");
  }
}

function updateInstallerNavigation(setupReady) {
  by("installer-tabs").hidden = dedicatedMode || !setupReady;
  by("step-indicator").hidden = activeStep === "vpn-step" || activeStep === "local-network-step"
    || (activeTab === "install" && (dedicatedMode || !setupReady));
}

function selectTab(tab, focus = false) {
  activeTab = tab;
  for (const name of ["sign", "install"]) {
    const selected = name === tab;
    const button = by(`${name}-tab`);
    button.setAttribute("aria-selected", String(selected));
    button.tabIndex = selected ? 0 : -1;
    by(`${name}-panel`).hidden = !selected;
  }
  const setupReady = readyToUpload();
  updateInstallerNavigation(setupReady);
  if (focus) {
    const target = setupReady && !dedicatedMode ? by(`${tab}-tab`)
      : tab === "sign" ? by(activeStep)?.querySelector("h1") : by(dedicatedMode ? "release-title" : "sign-new-app");
    target?.focus({preventScroll: true});
  }
  if (tab === "install") {
    void loadLibrary();
    if (dedicatedMode) void loadRelease();
  }
}

function setLibraryFeedback(message, error = false, installed = false) {
  const feedback = by("library-feedback");
  if (feedback.textContent !== message) feedback.textContent = message;
  feedback.toggleAttribute("data-error", error);
  by("install-notice").toggleAttribute("data-success", installed);
  by("install-trust").hidden = !installed;
}

function renderLibraryActions() {
  const connected = localDeviceReady();
  const locked = serverBusy || submitting || libraryPending;
  by("open-saved-apps").hidden = !connected || !!signedIn || !libraryActions.length;
  by("open-saved-apps").disabled = locked;
  by("release-install").disabled = !connected || locked || releaseLoading || !!releaseError;
  for (const {install, remove, app} of libraryActions) {
    const remaining = Date.parse(app.expires) - Date.now();
    const renew = needsRenewal(app, remaining);
    const days = Math.max(1, Math.round(remaining / dayMilliseconds));
    const label = renew ? "Resign (7d)" : `Install (${days}d)`;
    const allowed = renew ? app.canResign : app.canInstall;
    install.disabled = !allowed || !connected || locked;
    if (install.textContent !== label) install.textContent = label;
    const description = renew ? (signedIn ? "Re-sign and install " : "Sign in to re-sign and install ") + app.title
      : `Install ${app.title}, valid for about ${days} ${days === 1 ? "day" : "days"}`;
    install.setAttribute("aria-label", description);
    remove.disabled = locked;
  }
}

function needsRenewal(app, remaining = Date.parse(app.expires) - Date.now()) {
  return remaining <= dayMilliseconds || app.renewForDevice;
}

function libraryButtons(app) {
  const actions = document.createElement("div");
  actions.className = "library-actions";
  const install = document.createElement("button");
  install.type = "button";
  install.addEventListener("click", () => void requestLibraryAction(needsRenewal(app) ? "resign" : "reinstall", app.id));
  const remove = document.createElement("button");
  remove.type = "button";
  remove.className = "secondary delete";
  remove.textContent = "Delete";
  remove.setAttribute("aria-label", "Delete saved copy of " + app.title);
  remove.addEventListener("click", () => confirmLibraryDeletion(app));
  actions.append(install, remove);
  libraryActions.push({install, remove, app});
  return actions;
}

function renderReleaseBadge(title, latest) {
  const badge = document.createElement("span");
  badge.className = "release-badge";
  badge.toggleAttribute("data-latest", latest);
  badge.textContent = latest ? "Latest" : "Outdated";
  title.append(" ", badge);
}

function libraryRow(app) {
  const row = document.createElement("li");
  row.dataset.appId = app.id;
  const info = document.createElement("div");
  const title = document.createElement("h2");
  title.textContent = app.title;
  if (dedicatedMode && currentRelease && Number.isInteger(app.releaseVersion) && app.releaseVersion <= currentRelease.version) {
    renderReleaseBadge(title, app.releaseVersion === currentRelease.version);
  }
  info.append(title);
  const releaseVersion = dedicatedMode ? app.releaseVersionString ?? app.releaseVersion ?? app.version : app.version;
  if (releaseVersion || releaseVersion === 0) {
    const version = document.createElement("p");
    version.className = "note";
    version.textContent = (dedicatedMode ? "Version: " : "Version ") + releaseVersion;
    info.append(version);
  }
  if (dedicatedMode && app.releaseFilename) {
    const filename = document.createElement("p");
    filename.className = "note";
    filename.textContent = "File: " + app.releaseFilename;
    info.append(filename);
  }
  row.append(info, libraryButtons(app));
  return row;
}

function renderReleaseBanner() {
  const release = currentRelease;
  const saved = release && (savedApps.find(app => app.id === release.id)
    || savedApps.find(app => app.releaseVersion === release.version));
  const title = by("release-title");
  const appName = saved?.title || release?.title || savedApps[0]?.title;
  title.textContent = appName || "Latest release";
  if (appName && release) renderReleaseBadge(title, true);
  by("release-version").textContent = release ? "Version: " + (release.versionString ?? release.version) : "";
  by("release-filename").textContent = release ? "File: " + release.filename : "";
  const isInstalled = release && release.installedVersion === release.version;
  const status = by("release-status");
  status.textContent = releaseError || (release ? "" : "Checking for the latest release…");
  status.toggleAttribute("data-error", !!releaseError);
  const actions = by("release-actions");
  if (saved) actions.replaceChildren(libraryButtons(saved));
  else actions.replaceChildren();
  const install = by("release-install");
  install.hidden = !release || !!saved || !!releaseError;
  install.textContent = isInstalled ? "Install again" : "Install";
  by("release-retry").hidden = !releaseError;
  by("release-retry").disabled = releaseLoading;
  by("release-controls").hidden = !saved && install.hidden && !releaseError;
  return saved;
}

function renderLibrary() {
  libraryActions.length = 0;
  const saved = dedicatedMode ? renderReleaseBanner() : null;
  const apps = saved ? savedApps.filter(app => app !== saved) : savedApps;
  by("library-apps").replaceChildren(...apps.map(libraryRow));
  const notice = by("library-status");
  notice.textContent = libraryError || (apps.length ? "" : dedicatedMode ? "No older releases saved." : "No signed apps yet.");
  notice.toggleAttribute("data-error", !!libraryError);
  by("library-retry").hidden = !libraryError;
  renderLibraryActions();
}

async function loadRelease() {
  const read = ++releaseRead;
  releaseLoading = true;
  by("release-retry").disabled = true;
  renderLibraryActions();
  try {
    const release = await requestJSON("release", undefined, 20000);
    if (read !== releaseRead) return;
    currentRelease = release;
    releaseError = "";
  } catch (error) {
    if (read !== releaseRead) return;
    releaseError = error.message || "Could not check for the latest release.";
    showRecovery(releaseError);
  }
  releaseLoading = false;
  renderLibrary();
}

async function loadLibrary() {
  const read = ++libraryRead;
  by("library-retry").hidden = true;
  try {
    const {apps} = await requestJSON("library");
    if (read !== libraryRead) return;
    savedApps = apps;
    libraryError = "";
  } catch (error) {
    if (read !== libraryRead) return;
    libraryError = error.message || "Could not load saved apps.";
    showRecovery(libraryError);
  }
  renderLibrary();
}

function renderLibraryActivity(state) {
  renderLibraryActions();
  if (libraryPending) return;
  const jobId = state.installingId;
  const signing = !!state.signingStage;
  const running = !!jobId && (state.installing || signing || state.phase === "busy");
  const indicator = by("library-progress");
  indicator.hidden = !running;
  if (running) {
    libraryCompletion = "";
    const downloading = dedicatedMode && !signing && !state.installing;
    indicator.setAttribute("aria-label", signing ? "Signing progress" : downloading ? "Download progress" : "Installation progress");
    indicator.max = signing ? state.signingStages : 100;
    const completion = signing ? state.signingStage - 1 + (state.packingPercent ?? 0) / 100
      : downloading ? state.downloadPercent : state.installPercent;
    if (typeof completion === "number") indicator.value = completion;
    else indicator.removeAttribute("value");
  }
  if (libraryActionError) {
    setLibraryFeedback(libraryActionError, true);
  } else if (jobId) {
    const message = signing && typeof state.packingPercent === "number"
      ? state.message + " " + state.packingPercent + "%" : state.message;
    setLibraryFeedback(message, !!state.installError || state.phase === "error", state.phase === "done" && state.installed);
    if (state.phase === "done" && libraryCompletion !== jobId) {
      libraryCompletion = jobId;
      if (activeTab === "install") {
        void loadLibrary();
        if (dedicatedMode) void loadRelease();
      }
    }
  } else if (by("install-notice").hasAttribute("data-success")) {
    setLibraryFeedback("");
  }
}

async function requestLibraryAction(action, id) {
  if (libraryPending || serverBusy || submitting) return;
  keepAwake();
  if ((action === "resign" || action === "install-release") && !signedIn) {
    pendingAuthorizedAction = {action, id};
    selectTab("sign", true);
    return;
  }
  libraryPending = true;
  libraryActionError = "";
  libraryCompletion = "";
  const deleting = action === "delete";
  const downloading = action === "install-release";
  setLibraryFeedback(deleting ? "Deleting saved copy…" : action === "resign" ? "Starting re-signing…"
    : downloading ? "Starting download…" : "Starting installation…");
  if (!deleting) {
    const indicator = by("library-progress");
    indicator.removeAttribute("value");
    indicator.setAttribute("aria-label", action === "resign" ? "Signing progress"
      : downloading ? "Download progress" : "Installation progress");
    indicator.hidden = false;
  }
  renderLibraryActions();
  try {
    await requestJSON(action, id === undefined ? {} : {id});
    if (deleting) {
      await loadLibrary();
      setLibraryFeedback("Saved copy deleted.");
    }
  } catch (error) {
    libraryActionError = error.message;
    setLibraryFeedback(libraryActionError, true);
  } finally {
    libraryPending = false;
    try { await refresh(); }
    catch (_) { renderLibraryActions(); }
  }
}

function confirmLibraryDeletion(app) {
  pendingDeletion = app.id;
  by("library-delete-description").textContent = "Delete the saved copy of " + app.title + "? Installed copies stay on your device.";
  const dialog = by("library-delete-dialog");
  dialog.returnValue = "";
  dialog.showModal();
}

by("sign-tab").addEventListener("click", () => selectTab("sign"));
by("install-tab").addEventListener("click", () => selectTab("install"));
by("open-saved-apps").addEventListener("click", () => selectTab("install", true));
by("release-install").addEventListener("click", () => void requestLibraryAction("install-release"));
by("release-retry").addEventListener("click", () => void loadRelease());
by("sign-new-app").addEventListener("click", () => {
  openInstallAfterSetup = false;
  selectTab("sign", true);
});
by("library-retry").addEventListener("click", () => void loadLibrary());
by("library-delete-dialog").addEventListener("close", event => {
  const id = pendingDeletion;
  pendingDeletion = null;
  if (id && event.target.returnValue === "delete") void requestLibraryAction("delete", id);
});
by("installer-tabs").addEventListener("keydown", event => {
  if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
  event.preventDefault();
  const tab = event.key === "Home" ? "sign" : event.key === "End" ? "install"
    : activeTab === "sign" ? "install" : "sign";
  selectTab(tab, true);
});

function recordBrowser(event) {
  browserEvents.push(new Date().toISOString() + " " + event);
  if (browserEvents.length > 35) browserEvents.shift();
}

function recordConnectionDiagnostics(port, discovery, iosVersion) {
  const known = value => value === true ? "yes" : value === false ? "no" : "unknown";
  const permission = ["allowed", "authorization_denied", "disabled"].includes(localNetwork) ? localNetwork : "unknown";
  const remotePort = Number.isInteger(port) && port > 0 && port <= 65535 ? " remote pairing port=" + port : "";
  const discoveryStatus = typeof discovery === "string" && /^[a-z_]{1,32}$/.test(discovery) ? " Bonjour=" + discovery : "";
  const pairingStatus = pairingReady === true ? "verified" : pairingSaved ? "saved" : "unsaved";
  const version = typeof iosVersion === "string" && /^[0-9]+(?:\.[0-9]+){0,3}$/.test(iosVersion) ? "iOS " + iosVersion + ", " : "";
  const event = version + "VPN ready=" + known(vpnReady) + " remote pairing ready=" + known(remotePairingReady)
    + " developer mode=" + known(developerMode) + " local network=" + permission + remotePort
    + " pairing=" + pairingStatus + discoveryStatus;
  if (event !== lastConnectionDiagnostics) {
    lastConnectionDiagnostics = event;
    recordBrowser(event);
  }
}

let authDiagnosticEvents = [], installerBuildRecorded = false;
function showRecovery(message, auth = false, accountFull = false) {
  by("recovery-title").textContent = auth ? "Apple sign-in failed"
    : accountFull ? "Certificate limit reached" : "Installer error";
  by("recovery-instructions").textContent = auth
    ? "Check the reason above, then sign in again. Your saved pairing is kept."
    : accountFull ? "Your saved apps and pairing are kept when you sign out."
    : "If this keeps happening, close a-Shell mini and run the installer again.";
  const showRepair = !auth && !accountFull && pairingSaved && remotePairingReady !== true;
  by("recovery-repair").hidden = !showRepair;
  by("auth-retry").hidden = !auth;
  by("recovery-sign-out").hidden = !accountFull;
  copyDiagnostics.classList.toggle("secondary", accountFull || showRepair);
  by("recovery-message").textContent = message || "The installer encountered an error.";
  if (recoveryDialog.open) return;
  by("diagnostics-text").hidden = true;
  by("diagnostics-copy-help").hidden = true;
  copyDiagnostics.textContent = "Copy diagnostics";
  recoveryDialog.showModal();
}

recordBrowser("page loaded");
window.addEventListener("error", event => {
  if (!(event instanceof ErrorEvent)) return;
  recordBrowser("page script error");
  showRecovery("The installer page ran into an error.");
});
window.addEventListener("unhandledrejection", () => {
  recordBrowser("page promise error");
  showRecovery("The installer page ran into an error.");
});
async function copyBrowserDiagnostics(button, details, help) {
  const report = appName + " browser diagnostics\n" + browserEvents.join("\n")
    + (authDiagnosticEvents.length ? "\nApple sign-in diagnostics\n" + authDiagnosticEvents.map(item => JSON.stringify(item)).join("\n") : "");
  try {
    await navigator.clipboard.writeText(report);
    button.textContent = "Copied diagnostics";
  } catch (_) {
    details.hidden = false;
    details.value = report;
    if (help) help.hidden = false;
    details.focus();
    details.select();
    details.setSelectionRange(0, report.length);
  }
}

copyDiagnostics.addEventListener("click", () => {
  void copyBrowserDiagnostics(copyDiagnostics, by("diagnostics-text"), by("diagnostics-copy-help"));
});
by("remote-pairing-copy").addEventListener("click", event => {
  void copyBrowserDiagnostics(event.currentTarget, by("remote-pairing-diagnostics-text"), by("remote-pairing-copy-help"));
});

function requestJSON(path, body, timeout = 12000) {
  return new Promise((resolve, reject) => {
    const request = new XMLHttpRequest();
    const posting = body !== undefined;
    request.open(posting ? "POST" : "GET", path);
    request.timeout = timeout;
    if (posting) request.setRequestHeader("Content-Type", "application/json");
    const trace = path === "/healthz" ? "health" : path;
    if (path === "status") {
      activeStatusRequest = request;
      statusRequestStarted = Date.now();
      request.onloadend = () => {
        if (activeStatusRequest === request) activeStatusRequest = null;
      };
    }
    const unreachable = path === "status" ? "Lost connection to " + appName + "." : path === "device"
      ? "The device request did not get a response from " + appName + "."
      : appName + " is reconnecting. Keep this page open inside a-Shell mini.";
    const failRequest = (reason, message = unreachable) => {
      recordBrowser(trace + " " + reason);
      if (!["status", "/healthz", "release", "library"].includes(path)) showRecovery(message);
      reject(new Error(message));
    };
    request.onerror = () => failRequest("network error");
    request.ontimeout = () => failRequest("timeout");
    request.onabort = () => {
      if (path === "status" && resumeStatusPoll) {
        recordBrowser("status restarted after resume");
        resolve(null);
      } else failRequest("aborted");
    };
    request.onload = () => {
      let response;
      try { response = JSON.parse(request.responseText); } catch (_) {}
      if (request.status >= 200 && request.status < 300 && response) {
        if (posting && request.status === 202) lastServerError = "";
        if (trace === "health" || trace === "sign") recordBrowser(trace + " ok");
        return resolve(response);
      }
      const message = request.status === 404 ? "Open the page from the current terminal session."
        : response?.message || appName + " returned HTTP " + request.status + ".";
      failRequest(request.status >= 200 && request.status < 300 ? "invalid response" : "HTTP " + request.status, message);
    };
    request.send(posting ? JSON.stringify(body) : null);
  });
}

function upload(ipa) {
  return new Promise((resolve, reject) => {
    const request = new XMLHttpRequest();
    request.open("POST", "ipa");
    request.setRequestHeader("Content-Type", "application/octet-stream");
    request.setRequestHeader("X-IPA-Filename", encodeURIComponent(ipa.name));
    request.upload.onprogress = event => {
      if (event.lengthComputable) progress.value = 100 * event.loaded / event.total;
    };
    const failUpload = (reason, message) => {
      recordBrowser("ipa " + reason);
      showRecovery(message);
      reject(new Error(message));
    };
    request.onload = () => {
      if (request.status >= 200 && request.status < 300) return resolve();
      let message = "The IPA could not be staged.";
      try { message = JSON.parse(request.responseText).message || message; } catch (_) {}
      failUpload("HTTP " + request.status, message);
    };
    request.onerror = () => failUpload("network error", "Could not reach " + appName + " during upload.");
    request.onabort = () => failUpload("aborted", "The IPA upload was interrupted.");
    request.send(ipa);
  });
}

function setResendOpen(open) {
  by("native-resend").setAttribute("aria-expanded", String(open));
  by("native-resend-options").hidden = !open;
}

function render(state) {
  const options = by("native-code-options");
  options.hidden = state.phase !== "code";
  if (options.hidden || state.challenge !== challenge) setResendOpen(!!state.codeUnknown);
  if (!options.hidden) {
    const select = by("native-code-number");
    const numbers = state.codeOptions || [];
    const key = JSON.stringify(numbers);
    if (select.dataset.options !== key) {
      select.replaceChildren(...numbers.map(number => {
        const option = document.createElement("option");
        option.value = number.id; option.textContent = number.label; return option;
      }));
      select.dataset.options = key;
    }
    const choosingNumber = numbers.length > 1;
    select.hidden = !choosingNumber;
    by("native-code-number-label").hidden = !choosingNumber;
    by("native-send-sms").hidden = !numbers.length;
    by("native-send-sms").textContent = numbers.length === 1 ? numbers[0].label : "Send by text message";
  }

  if (!installerBuildRecorded && typeof state.installerVersion === "string") {
    recordBrowser("installer build " + state.installerVersion);
    installerBuildRecorded = true;
  }
  authDiagnosticEvents = Array.isArray(state.authDiagnostics) ? state.authDiagnostics.slice(-40) : [];
  const error = state.installError || state.phase === "error" ? state.message : "";
  if (error && error !== lastServerError) {
    recordBrowser(state.installError ? "installation failed" : "installer operation failed");
    showRecovery(error, state.authError === true, state.accountFull === true);
  }
  lastServerError = error;
  const hadConnection = localDeviceReady();
  const hadAccount = !!signedIn;
  serverBusy = ["uploading", "busy", "code"].includes(state.phase) || !!state.installing;
  const locked = submitting || serverBusy || libraryPending;
  by("sign").disabled = locked || !file.files.length;
  by("login").disabled = locked;
  by("logout").disabled = locked;
  signedIn = state.signedIn || "";
  linking = state.linking;
  if (state.dedicated === true && !dedicatedMode) {
    dedicatedMode = true;
    by("release-banner").hidden = false;
    by("release-history").hidden = false;
    by("sign-new-app").hidden = true;
    by("install-panel").removeAttribute("role");
    by("install-panel").setAttribute("aria-labelledby", "release-title");
    by("sign-panel").removeAttribute("role");
    by("sign-panel").removeAttribute("aria-labelledby");
  }
  vpnReady = state.vpnReady === true ? true : state.vpnReady === false ? false : null;
  localNetwork = state.localNetwork ?? null;
  remotePairingReady = state.remotePairingReady;
  pairingSaved = state.paired === true;
  pairingReady = state.pairingReady === true ? true : state.pairingReady === false ? false : null;
  developerMode = state.developerMode;
  recordConnectionDiagnostics(state.remotePairingPort, state.remotePairingDiscovery, state.iosVersion);
  const paired = state.paired;
  repair = !!paired && pairingReady === false;
  pairHelp.hidden = linking;
  const repairInstall = paired && state.installError && /pairing|different (?:device|iphone)/i.test(state.message);
  by("repair-pair").hidden = !repairInstall;
  by("repair-pair").disabled = locked;
  by("pairing-recovery").disabled = locked || linking || sendingLink;
  by("pair-code").hidden = !state.pairingCode;
  by("pair-code").textContent = state.pairingCode || "";
  by("pair-network-help").hidden = !linking || !!state.pairingCode;
  showInstallerStep();
  showLinkActivity(locked);
  if (linking || (state.linkMessage && pairingReady)) linkRequestError = "";
  const notice = sendingLink && !linking ? "Starting pairing…"
    : linkRequestError || state.linkMessage || (readyToUpload() ? "Device linked." : "");
  setDeviceStatus(notice, !!linkRequestError);
  form.hidden = dedicatedMode || activeStep !== "ipa-step";
  by("account-form").hidden = !!signedIn || state.phase === "code";
  by("logout").hidden = !signedIn;
  by("header-account").hidden = !signedIn;
  by("signed-in").textContent = signedIn ? state.signedInDisplay || "Apple Account" : "";
  if (signedIn && !hadAccount) by("email").value = "";
  const connected = localDeviceReady();
  const setupReady = readyToUpload();
  const signedOut = hadAccount && !signedIn;
  if (activeTab === "install" && (!connected || linking || sendingLink || signedOut)) {
    openInstallAfterSetup = true;
    selectTab("sign", true);
  }
  updateInstallerNavigation(setupReady);
  const finishedStartup = setupReady && (openInstallAfterSetup || (dedicatedMode && activeTab !== "install"));
  if (finishedStartup) openInstallAfterSetup = false;
  if (pendingAuthorizedAction && setupReady && !locked) {
    const {action, id} = pendingAuthorizedAction;
    pendingAuthorizedAction = null;
    selectTab("install", true);
    void requestLibraryAction(action, id);
  } else if (finishedStartup) {
    selectTab("install", activeTab !== "install");
  } else if ((activeTab === "install" || (connected && !signedIn))
      && (hadConnection !== connected || hadAccount !== !!signedIn)) {
    void loadLibrary();
  }
  renderLibraryActivity(state);
  signingActive = !!state.signingStage;
  lastPackingPercent = state.packingPercent;
  if (state.signingStage !== lastSigningStage) {
    recordBrowser(state.signingStage ? "signing stage " + state.signingStage : "signing " + state.phase);
    lastSigningStage = state.signingStage;
  }
  const libraryOperation = !!state.installingId;
  signingProgress.hidden = libraryOperation || (!signingActive && !startingSigner);
  if (libraryOperation) {
    setStatus(userMessage, !!userMessage);
  } else if (signingActive) {
    const percent = state.packingPercent;
    const message = percent === null ? state.message : state.message + " " + percent + "%";
    signingProgress.max = state.signingStages;
    signingProgress.value = state.signingStage - 1 + (percent ?? 0) / 100;
    signingProgress.setAttribute("aria-valuetext", `Step ${state.signingStage} of ${state.signingStages}. ${message}`);
    userMessage = "";
    setStatus(message);
  } else if (!submitting) {
    setStatus(userMessage || state.message, !!userMessage || state.phase === "error" || !!state.installError);
  }
  const changed = challenge !== state.challenge;
  challenge = state.challenge;
  if (changed) code.value = "";
  codeForm.hidden = state.phase !== "code" || !challenge;
  if (changed && !codeForm.hidden) codeForm.scrollIntoView({block: "nearest"});
  by("verify").disabled = verifying || !!state.codeUnknown;
  const result = state.phase === "done" ? state.result : null;
  if (state.phase === "error") autoInstall = null;
  if (result) {
    const resultChanged = result.libraryId !== lastResultId;
    lastResultId = result.libraryId;
    if (autoInstall && result.libraryId !== autoInstall.previousId && readyToUpload()) {
      autoInstall = null;
      if (activeTab !== "install") selectTab("install", true);
      if (!state.installed) void requestLibraryAction("install");
    } else if (resultChanged && activeTab === "install" && !state.installingId) {
      void loadLibrary();
    }
  }
}

async function requestPairing(replace) {
  if (sendingLink || linking) return;
  keepAwake();
  sendingLink = true;
  linkRequestError = "";
  showInstallerStep();
  showLinkActivity();
  setDeviceStatus("Starting pairing…");
  form.hidden = true;
  try {
    await requestJSON("device", {replace});
  } catch (error) {
    linkRequestError = error.message;
    setDeviceStatus(linkRequestError, true);
  } finally {
    sendingLink = false;
    try { await refresh(); }
    catch (error) {
      showLinkActivity();
      setDeviceStatus(linkRequestError || error.message, true);
    }
  }
}

by("device-form").addEventListener("submit", event => {
  event.preventDefault();
  void requestPairing(repair);
});
by("repair-pair").addEventListener("click", () => {
  selectTab("sign", true);
  void requestPairing(true);
});
by("pairing-recovery").addEventListener("click", () => {
  void requestPairing(true);
});

by("account-form").addEventListener("submit", async event => {
  event.preventDefault();
  by("login").disabled = true;
  userMessage = "";
  const account = {email: by("email").value.trim(), password: by("password").value};
  by("password").value = "";
  try { await requestJSON("login", account); }
  catch (error) { userMessage = error.message; }
  finally { account.password = ""; }
  try { await refresh(); } catch (_) {}
});

by("auth-retry").addEventListener("click", () => {
  recoveryDialog.close();
  by("password").focus();
});
async function signOut() {
  try {
    await requestJSON("logout", {});
    userMessage = "";
  } catch (error) {
    if (activeTab === "install") setLibraryFeedback(error.message, true);
    else userMessage = error.message;
  }
  try { await refresh(); } catch (_) {}
}

by("logout").addEventListener("click", () => void signOut());
by("new-account-open").addEventListener("click", () => by("new-account-dialog").showModal());
by("recovery-repair").addEventListener("click", () => {
  recoveryDialog.close();
  selectTab("sign", true);
  void requestPairing(true);
});
by("recovery-sign-out").addEventListener("click", () => {
  recoveryDialog.close();
  void signOut();
});

async function refresh() {
  const read = ++statusRead;
  let state;
  try {
    state = await requestJSON("status");
  } catch (error) {
    if (read !== statusRead) return;
    statusFailures++;
    if (statusFailures === 1) showRecovery(error.message);
    throw error;
  }
  if (read !== statusRead || !state) return;
  if (statusFailures) recordBrowser("status recovered");
  statusFailures = 0;
  connectionStatus.hidden = true;
  try {
    render(state);
    renderFailed = false;
  } catch (_) {
    if (!renderFailed) {
      recordBrowser("status render error");
      showRecovery("The installer page ran into an error.");
      renderFailed = true;
    }
  }
}

async function poll() {
  if (polling || document.hidden) return;
  clearTimeout(pollTimer);
  polling = true;
  try {
    await refresh();
  } catch (error) {
    const message = statusFailures >= 3 ? appName + " is unreachable. Restart it in a-Shell mini." : error.message;
    if (signingActive || startingSigner) {
      if (connectionStatus.hidden) {
        const packing = lastPackingPercent === null ? "" : ", packing " + lastPackingPercent + "%";
        recordBrowser("signing status interrupted at stage " + lastSigningStage + packing);
        connectionStatus.textContent = "Connection interrupted. Waiting for " + appName + " to respond…";
      }
      connectionStatus.hidden = false;
      probeListener();
    } else if (linking || sendingLink) {
      if (statusFailures >= 3) linkProgress.hidden = true;
      setDeviceStatus(message, true);
    } else if (!submitting && statusFailures > 1) {
      if (status.hidden) {
        connectionStatus.textContent = message;
        connectionStatus.hidden = false;
      } else setStatus(message, true);
    }
  } finally {
    polling = false;
    pollTimer = setTimeout(poll, resumeStatusPoll ? 0 : (statusFailures ? 2000 : 800));
    resumeStatusPoll = false;
  }
}

function probeListener() {
  if (probingHealth) return;
  probingHealth = true;
  requestJSON("/healthz", undefined, 3000).then(() => {
    if (!connectionStatus.hidden) {
      connectionStatus.textContent = "Connection interrupted. Waiting for signing status…";
    }
  }).catch(() => {}).finally(() => { probingHealth = false; });
}

document.addEventListener("visibilitychange", () => {
  recordBrowser(document.hidden ? "page hidden" : "page resumed");
  if (document.hidden) return;
  if (dedicatedMode && activeTab === "install" && !serverBusy) void loadRelease();
  if (activeStatusRequest && Date.now() - statusRequestStarted > 2000) {
    resumeStatusPoll = true;
    activeStatusRequest.abort();
  }
  poll();
});
window.addEventListener("pageshow", poll);
window.addEventListener("focus", poll);

file.addEventListener("change", () => {
  if (readyToUpload() && !serverBusy && !submitting && !libraryPending) by("sign").disabled = !file.files.length;
});

form.addEventListener("submit", async event => {
  event.preventDefault();
  if (submitting || serverBusy || libraryPending) return;
  keepAwake();
  const ipa = file.files[0];
  if (!ipa || !/\.ipa$/i.test(ipa.name) || ipa.size === 0 || ipa.size > 2147483648) {
    const message = "Choose a .ipa file up to 2 GiB.";
    recordBrowser("invalid IPA selection");
    userMessage = message;
    setStatus(message, true);
    showRecovery(message);
    return;
  }
  if (!readyToUpload()) {
    const message = "Turn on WireGuard and complete setup before signing.";
    recordBrowser("sign requested before setup finished");
    userMessage = message;
    setStatus(message, true);
    showRecovery(message);
    return;
  }
  submitting = true;
  const previousId = lastResultId;
  autoInstall = null;
  userMessage = "";
  by("sign").disabled = true;
  progress.hidden = false;
  progress.value = 0;
  setStatus("Copying the IPA to local storage…");
  try {
    await upload(ipa);
    progress.hidden = true;
    startingSigner = true;
    signingProgress.removeAttribute("value");
    signingProgress.removeAttribute("aria-valuetext");
    signingProgress.hidden = false;
    setStatus("Starting signer…");
    await requestJSON("sign", {});
    autoInstall = {previousId};
    signingActive = true;
  } catch (error) {
    signingProgress.hidden = true;
    userMessage = error.message;
    setStatus(userMessage, true);
  } finally {
    startingSigner = false;
    submitting = false;
    progress.hidden = true;
    try { await refresh(); } catch (_) {}
  }
});

codeForm.addEventListener("submit", async event => {
  event.preventDefault();
  if (!challenge || verifying) return;
  verifying = true;
  userMessage = "";
  by("verify").disabled = true;
  try {
    await requestJSON("code", {challenge, code: code.value});
    code.value = "";
  } catch (error) {
    userMessage = error.message;
    setStatus(userMessage, true);
  } finally {
    verifying = false;
    by("verify").disabled = false;
    try { await refresh(); } catch (_) {}
  }
});
poll();

async function nativeCodeAction(action) {
  setResendOpen(false);
  try { await requestJSON("code", {challenge, action, number_id:Number(by("native-code-number").value)}); }
  catch(error) { showRecovery(error.message, true); }
  try { await refresh(); } catch (_) {}
}
by("native-resend").onclick = () => setResendOpen(by("native-resend-options").hidden);
by("native-send-sms").onclick = () => void nativeCodeAction("sms");
by("native-use-devices").onclick = () => void nativeCodeAction("devices");

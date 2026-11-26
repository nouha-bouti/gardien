// Connexion et appels à l'API, partagés par les pages.
// auth = "cognito" : page de connexion Amazon Cognito, jeton d'identité dans l'en-tête X-Id-Token
// auth = "dev"     : choix d'un utilisateur dans une liste (en local uniquement)
const C = window.GARDIEN || { api: "/api", auth: "dev" };
const memoire = {};
const stockage = {  // sessionStorage peut être bloqué : on retombe sur la mémoire
  get: k => { try { return sessionStorage.getItem(k) ?? memoire[k] ?? null; } catch { return memoire[k] ?? null; } },
  set: (k, v) => { memoire[k] = v; try { sessionStorage.setItem(k, v); } catch {} },
  del: k => { delete memoire[k]; try { sessionStorage.removeItem(k); } catch {} },
};

function jetonValide(t) {
  try {
    const p = JSON.parse(atob(t.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
    return p.exp * 1000 > Date.now() + 30000;
  } catch { return false; }
}

function connexionCognito() {
  location.href = `${C.cognitoDomain}/login?client_id=${C.clientId}&response_type=token`
    + `&scope=openid+email&redirect_uri=${encodeURIComponent(C.redirect)}`;
}

// Retour de la page Cognito : le jeton arrive dans l'adresse (#id_token=...)
if (location.hash.includes("id_token=")) {
  stockage.set("id_token", new URLSearchParams(location.hash.slice(1)).get("id_token"));
  history.replaceState(null, "", location.pathname);
}

function connecte() {
  if (C.auth === "cognito") return jetonValide(stockage.get("id_token") || "");
  return !!stockage.get("dev_email");
}

async function api(chemin, options = {}) {
  const headers = { "Content-Type": "application/json", ...(options.headers || {}) };
  if (C.auth === "cognito") headers["X-Id-Token"] = stockage.get("id_token") || "";
  else headers["X-Dev-Email"] = stockage.get("dev_email") || "";
  const r = await fetch(C.api + chemin, { ...options, headers });
  if (r.status === 401 && C.auth === "cognito") { stockage.del("id_token"); connexionCognito(); }
  return r;
}

function deconnexion() {
  stockage.del("id_token"); stockage.del("dev_email");
  if (C.auth === "cognito")
    location.href = `${C.cognitoDomain}/logout?client_id=${C.clientId}&logout_uri=${encodeURIComponent(C.redirect)}`;
  else location.reload();
}

const databaseHost = /^(?:[a-z\d-]+\.firebaseio\.com|[a-z\d-]+\.[a-z\d-]+\.firebasedatabase\.app)$/;
const uidPattern = /^[a-z\d_-]{1,128}$/i;

export function connectionDetails({ apiKey, databaseURL, parentUID }) {
  let url;
  try {
    url = new URL(databaseURL.trim());
  } catch {
    throw new Error("Укажите URL Firebase Realtime Database.");
  }
  if (url.protocol !== "https:" || !databaseHost.test(url.hostname) ||
      url.username || url.password || url.port || url.pathname !== "/" || url.search || url.hash) {
    throw new Error("Укажите корневой HTTPS-адрес Firebase Realtime Database.");
  }
  if (!uidPattern.test(parentUID.trim()) || !/^[a-z\d_-]+$/i.test(apiKey.trim())) {
    throw new Error("Проверьте Web API Key и UID родителя.");
  }
  return { apiKey: apiKey.trim(), databaseURL: url.origin, parentUID: parentUID.trim() };
}

async function jsonRequest(url, options) {
  const response = await fetch(url, {
    ...options,
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(10000)
  });
  const body = await response.json();
  if (!response.ok) {
    const code = body?.error?.message;
    throw new Error(typeof code === "string" && /^[A-Z_]+$/.test(code)
      ? code
      : `Firebase HTTP ${response.status}`);
  }
  return body;
}

export async function signIn(connection, email, password) {
  const url = new URL("https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword");
  url.searchParams.set("key", connection.apiKey);
  const result = await jsonRequest(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ email, password, returnSecureToken: true })
  });
  if (typeof result.localId !== "string" || !uidPattern.test(result.localId) ||
      result.localId === connection.parentUID) {
    throw new Error("Для расширения нужна отдельная учётная запись ребёнка.");
  }
  return {
    ...connection,
    uid: result.localId,
    idToken: result.idToken,
    refreshToken: result.refreshToken,
    expiresAt: Date.now() + Number(result.expiresIn) * 1000
  };
}

export async function refresh(session) {
  const url = new URL("https://securetoken.googleapis.com/v1/token");
  url.searchParams.set("key", session.apiKey);
  const result = await jsonRequest(url, {
    method: "POST",
    body: new URLSearchParams({ grant_type: "refresh_token", refresh_token: session.refreshToken })
  });
  if (result.user_id !== session.uid) {
    throw new Error("UID сессии изменился. Войдите повторно.");
  }
  return {
    ...session,
    idToken: result.id_token,
    refreshToken: result.refresh_token,
    expiresAt: Date.now() + Number(result.expires_in) * 1000
  };
}

export function database(session, path, method = "GET", body) {
  const url = new URL(`/families/${session.parentUID}/${path}.json`, session.databaseURL);
  url.searchParams.set("auth", session.idToken);
  return jsonRequest(url, {
    method,
    ...(body === undefined ? {} : {
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body)
    })
  });
}

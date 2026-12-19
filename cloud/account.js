import {decodeJwt, verifyJwt} from "@clerk/backend/jwt";

const site = "https://scubadive.dev";
// Clerk's session category. JWT templates and machine tokens cannot stand in
// for a user session, even if signed by the same Clerk instance.
const sessionCategory = "cl_B7d4PD111AAA";

function deny(status) {
  const headers = {"Cache-Control":"no-store"};
  if (status === 401) headers["WWW-Authenticate"] = "Bearer";
  if (status === 405) headers.Allow = "GET";
  return new Response(null, {status, headers});
}

// Only the pinned public key is needed. No cookies, implicit redirects,
// requests to Clerk or account writes are involved in this identity check.
export async function account(request, env) {
  const {CLERK_ISSUER: issuer, CLERK_JWT_KEY: key} = env;
  if (typeof issuer !== "string" || !/^https:\/\/[a-z0-9.-]+$/.test(issuer) ||
      typeof key !== "string" || !/^-----BEGIN PUBLIC KEY-----[\s\w+/=]+-----END PUBLIC KEY-----\s*$/.test(key))
    return deny(503);
  if (request.method !== "GET") return deny(405);
  const url = new URL(request.url);
  if (url.pathname !== "/api/account" || url.search) return deny(400);
  const origin = request.headers.get("Origin");
  if (origin !== null && origin !== site) return deny(403);
  const auth = request.headers.get("Authorization") || "";
  if (auth.length > 8192 || !/^Bearer [\w-]+\.[\w-]+\.[\w-]+$/i.test(auth)) return deny(401);

  try {
    const token = auth.slice(7);
    const {header} = decodeJwt(token);
    if (header.alg !== "RS256" || header.cat !== sessionCategory) return deny(401);
    // Verify the SPKI public key directly so the SDK supports either Clerk
    // RSA key size. Never select keys or an issuer from unverified claims.
    const claims = await verifyJwt(token, {
      key, issuer, headerType:"JWT", clockSkewInMs:0,
      authorizedParties: origin === null ? undefined : [site],
    });
    // Native clients may omit both Origin and azp. A supplied azp must match
    // an allowed party even if the request itself has no Origin header.
    if (claims.azp !== undefined && claims.azp !== site && claims.azp !== issuer) return deny(401);
    if (typeof claims.sid !== "string" || !/^sess_[a-zA-Z0-9]+$/.test(claims.sid) ||
        !/^user_[a-zA-Z0-9]+$/.test(claims.sub) || claims.act !== undefined ||
        (claims.sts !== undefined && claims.sts !== "active") ||
        ![claims.iat, claims.exp, claims.nbf].every(Number.isSafeInteger)) return deny(401);
    return Response.json({userId:claims.sub}, {headers:{"Cache-Control":"no-store"}});
  } catch {
    return deny(401);
  }
}

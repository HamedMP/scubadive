import {test} from "node:test";
import assert from "node:assert/strict";
import {generateKeyPairSync, sign} from "node:crypto";
import {account} from "../cloud/account.js";

const site = "https://scubadive.dev";
const issuer = "https://development.example.invalid";
const path = site + "/api/account";
const now = Math.floor(Date.now()/1000);
const claims = {iss:issuer, sub:"user_123", sid:"sess_456", iat:now, nbf:now-5, exp:now+120, v:2};
const header = {alg:"RS256", typ:"JWT", cat:"cl_B7d4PD111AAA", kid:"test"};
const encode = value => Buffer.from(JSON.stringify(value)).toString("base64url");

function fixture(modulusLength) {
  const {privateKey, publicKey} = generateKeyPairSync("rsa", {modulusLength});
  const env = {CLERK_ISSUER:issuer, CLERK_JWT_KEY:publicKey.export({type:"spki", format:"pem"})};
  function jwt(changes={}, metadata={}) {
    const input = encode({...header,...metadata}) + "." + encode({...claims,...changes});
    return input + "." + sign("RSA-SHA256", Buffer.from(input), privateKey).toString("base64url");
  }
  return {env,jwt};
}
const {env,jwt} = fixture(2048);
const request = (token,headers={}) => new Request(path,{headers:{Authorization:"Bearer "+token,...headers}});

async function expectStatus(req, code, config=env) {
  const response = await account(req, config);
  assert.equal(response.status,code);
  assert.equal(response.headers.get("Cache-Control"),"no-store");
  assert.equal(response.headers.has("Set-Cookie"),false);
  assert.equal(response.headers.has("Access-Control-Allow-Origin"),false);
  if (code === 200) assert.deepEqual(await response.json(),{userId:claims.sub});
  else assert.equal(await response.text(),"");
}

test("native bearer sessions return only userId with either RSA key size",async () => {
  await expectStatus(request(jwt({email:"ignored@example.invalid",plan:"ignored"})),200);
  const newer = fixture(3072);
  await expectStatus(request(newer.jwt()),200,newer.env);
  await expectStatus(request(newer.jwt()),401);
});

test("GET only, disabled without a pinned issuer and key, ignores cookie auth",async () => {
  const token=jwt();
  for (const config of [{},{CLERK_ISSUER:issuer},{CLERK_JWT_KEY:env.CLERK_JWT_KEY},
    {...env,CLERK_ISSUER:"http://example.invalid"},{...env,CLERK_JWT_KEY:"invalid"}])
    await expectStatus(request(token),503,config);
  await expectStatus(new Request(path,{method:"POST"}),405);
  await expectStatus(new Request(path+"?token="+token),400);
  await expectStatus(new Request(path,{headers:{Cookie:"__session="+token}}),401);
  for (const value of ["","Basic "+token,"Bearer "+token+", Bearer "+token,"Bearer a.b.c","Bearer "+"a".repeat(8192)])
    await expectStatus(new Request(path,{headers:{Authorization:value}}),401);
});

test("browser requests require same origin and matching azp, native azp still checked",async () => {
  await expectStatus(request(jwt({azp:site}),{Origin:site}),200);
  await expectStatus(request(jwt({azp:site})),200);
  await expectStatus(request(jwt({azp:issuer})),200);
  await expectStatus(request(jwt(),{Origin:site}),401);
  await expectStatus(request(jwt({azp:issuer}),{Origin:site}),401);
  for (const origin of ["null","https://sub.scubadive.dev","https://scubadive.dev.invalid"])
    await expectStatus(request(jwt({azp:site}),{Origin:origin}),403);
  for (const azp of [null,"","https://other.invalid", [site]])
    await expectStatus(request(jwt({azp})),401);
});

test("reject wrong instance, expired, pending, impersonated and non-session JWTs",async () => {
  for (const fields of [{iss:issuer+"/"},{iss:undefined},{iss:site},{exp:now-1},{nbf:now+30},
    {iat:now+30},{iat:undefined},{sid:undefined},{sid:"machine"},{sub:"org_123"},
    {sts:"pending"},{act:{sub:"user_99"}}])
    await expectStatus(request(jwt(fields)),401);
  for (const meta of [{cat:undefined},{cat:"cl_B7d4PD222AAA"},{typ:"at+jwt"},{alg:"none"}])
    await expectStatus(request(jwt({},meta)),401);
  const pieces=jwt().split(".");
  pieces[1]=encode({...claims,sub:"user_changed"});
  await expectStatus(request(pieces.join(".")),401);
});

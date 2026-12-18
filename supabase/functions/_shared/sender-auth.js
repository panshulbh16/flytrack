// Receiving-MX attestation, shared by the email worker and its HTTP adapter.
// Trust boundary: https://developers.cloudflare.com/email-service/api/route-emails/email-handler/
// Only the first individual raw Authentication-Results field belongs to Cloudflare on this path.
// This is a conservative RFC 8601 parser: unsupported/ambiguous syntax never authenticates a sender.

export const RECEIVING_AUTH_SERVICE = "mx.cloudflare.net";

export function senderAddress(from) {
  if (typeof from !== "string" || /[\r\n\x00-\x1f\x7f]/.test(from)) return null;
  let address = from.trim();
  if (address.includes("<")) {
    const match = /^(?:"(?:[^"\\]|\\.)*"|[^<>,@"]*)\s*<([^<>]+)>$/.exec(address);
    if (!match) return null;
    address = match[1];
  }
  if (address.length > 320 || address.indexOf("@") > 64) return null;
  const match = /^[^\s<>()@,;:"\\]+@([^\s@]+)$/.exec(address);
  return match && domainName(match[1]) ? address.toLowerCase() : null;
}

export function senderDomain(from) {
  const address = senderAddress(from);
  return address ? address.slice(address.lastIndexOf("@") + 1) : null;
}

function domainName(value) {
  if (typeof value !== "string" || value.length > 253 || /[^\x00-\x7f]/.test(value)) return null;
  const domain = value.toLowerCase();
  const labels = domain.split(".");
  if (labels.length < 2 || labels.some((label) => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) return null;
  return domain;
}

// Preserve quoted strings and nested comments so an attacker cannot smuggle a result through
// punctuation in a comment/reason string. Folded CRLF is permitted; bare newlines/controls are not.
function lex(value) {
  if (typeof value !== "string" || value.length > 16384) return null;
  value = value.replace(/\r\n[ \t]+/g, " ");
  if (/[\r\n\x00-\x08\x0b-\x1f\x7f]/.test(value)) return null;
  const tokens = [];
  for (let i = 0; i < value.length;) {
    const c = value[i];
    if (/[ \t]/.test(c)) { i++; continue; }
    if (c === "(") {
      let depth = 1; i++;
      while (i < value.length && depth) {
        if (value[i] === "\\") { i += 2; continue; }
        if (value[i] === "(") { if (++depth > 8) return null; }
        if (value[i] === ")") depth--;
        i++;
      }
      if (depth) return null;
      continue;
    }
    if (c === ")") return null;
    if (c === ";" || c === "=") { tokens.push({ value: c, quoted: false }); i++; continue; }
    if (c === '"') {
      let text = ""; let closed = false; i++;
      while (i < value.length) {
        if (value[i] === '"') { closed = true; i++; break; }
        if (value[i] === "\\") { i++; if (i >= value.length) return null; }
        text += value[i++];
      }
      if (!closed) return null;
      tokens.push({ value: text, quoted: true });
    } else {
      const start = i;
      while (i < value.length && !/[ \t();="]/.test(value[i])) i++;
      if (i === start) return null;
      tokens.push({ value: value.slice(start, i), quoted: false });
    }
    if (tokens.length > 1024) return null;
  }
  return tokens;
}

export function parseAuthenticationResults(value) {
  const tokens = lex(value);
  if (!tokens?.length) return null;
  let i = 0;
  const authservId = tokens[i++].value.toLowerCase();
  const punctuation = (token, value) => token && !token.quoted && token.value === value;
  if (!punctuation(tokens[i], ";")) {
    if (tokens[i]?.quoted || tokens[i++]?.value !== "1") return null;
  }
  const results = [];
  while (i < tokens.length) {
    if (!punctuation(tokens[i++], ";")) return null;
    if (tokens[i]?.value.toLowerCase() === "none" && !tokens[i].quoted) {
      return i + 1 === tokens.length && !results.length ? { authservId, results } : null;
    }
    const methodToken = tokens[i++];
    if (!methodToken || methodToken.quoted || !/^[a-z][a-z0-9_-]*(?:\/1)?$/i.test(methodToken.value)) return null;
    const method = methodToken.value;
    if (!punctuation(tokens[i++], "=")) return null;
    const result = tokens[i++];
    if (!result || result.quoted || !/^[a-z][a-z0-9_-]*$/i.test(result.value)) return null;
    const properties = {};
    while (i < tokens.length && !punctuation(tokens[i], ";")) {
      const property = tokens[i++];
      if (property.quoted || !/^(?:reason|[a-z][a-z0-9_-]*\.[a-z][a-z0-9_-]*)$/i.test(property.value) || !punctuation(tokens[i++], "=")) return null;
      const val = tokens[i++];
      const key = property.value.toLowerCase();
      if (!val || (!val.quoted && /[;=,]/.test(val.value)) || Object.hasOwn(properties, key)) return null;
      properties[key] = val.value;
    }
    results.push({ method: method.toLowerCase().replace(/\/1$/, ""), result: result.value.toLowerCase(), properties });
  }
  return results.length ? { authservId, results } : null;
}

export function attestCloudflareSender(email) {
  const headers = Array.isArray(email?.headers) ? email.headers : [];
  // Reject obsolete whitespace aliases too: another verifier must not resolve a different From.
  const fromHeaders = headers.filter((h) => typeof h?.key === "string" && h.key.trim().toLowerCase() === "from");
  if (fromHeaders.length !== 1 || fromHeaders[0].key.toLowerCase() !== "from") return { status: "failed", proof: null };
  const address = senderAddress(fromHeaders[0].value);
  const domain = senderDomain(address);
  if (!address || !domain || address !== senderAddress(email?.from?.address)) return { status: "failed", proof: null };
  const first = headers.find((h) => typeof h?.key === "string" && h.key.trim().toLowerCase() === "authentication-results");
  if (first && first.key.toLowerCase() !== "authentication-results") return { status: "unavailable", proof: null };
  const parsed = parseAuthenticationResults(first?.value);
  if (!parsed || parsed.authservId !== RECEIVING_AUTH_SERVICE) return { status: "unavailable", proof: null };
  const dmarc = parsed.results.filter((result) => result.method === "dmarc");
  if (dmarc.length !== 1) return { status: "failed", proof: null };
  if (["temperror", "permerror"].includes(dmarc[0].result)) return { status: "unavailable", proof: null };
  // DMARC authenticates the unique From domain at the receiving MX. header.from is optional in
  // RFC8601/Cloudflare's documented result; when supplied it must agree, never override From.
  if (dmarc[0].result !== "pass" || (Object.hasOwn(dmarc[0].properties, "header.from") &&
    domainName(dmarc[0].properties["header.from"]) !== domain)) return { status: "failed", proof: null };
  return { status: "verified", proof: { v: 1, authserv_id: RECEIVING_AUTH_SERVICE, from_domain: domain, dmarc: "pass" } };
}

// Call only after the HTTP adapter has verified the worker HMAC over this exact payload.
export function validSenderAttestation(raw, from) {
  const proof = raw && typeof raw === "object" && !Array.isArray(raw) ? raw.sender_auth : null;
  const canonical = raw?.sender_address;
  const actual = typeof from === "string" ? (/<([^<>]+)>$/.exec(from)?.[1] ?? from).trim().toLowerCase() : null;
  const address = senderAddress(canonical);
  const domain = senderDomain(address);
  if (!address || canonical !== address || actual !== address) return false;
  return Boolean(domain && proof && typeof proof === "object" && !Array.isArray(proof) &&
    proof.v === 1 && proof.authserv_id === RECEIVING_AUTH_SERVICE && proof.dmarc === "pass" &&
    proof.from_domain === domain);
}

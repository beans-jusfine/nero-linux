// SPDX-License-Identifier: MIT
// Copyright (C) 2026 beans-jusfine
// Same-origin, streaming proxy for immutable GitHub release assets. It
// preserves byte ranges and validators because EROFS images are read lazily.
import { defineHandler } from "nitro";

const REPO = "beans-jusfine/nero-linux";
const ALLOWED_TAG = /^[A-Za-z0-9._-]{1,100}$/;
const ALLOWED_FILE = /^[A-Za-z0-9._-]{1,120}$/;

export default defineHandler(async (event) => {
  const cors = {
    "access-control-allow-origin": "*",
    "access-control-allow-methods": "GET, HEAD, OPTIONS",
    "access-control-allow-headers": "Range, If-Range, If-None-Match, If-Modified-Since",
    "access-control-expose-headers": "Accept-Ranges, Content-Length, Content-Range, ETag, Last-Modified",
  };
  if (event.req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: cors });
  }

  const prefix = "/release-assets/";
  const raw = event.url.pathname.startsWith(prefix)
    ? event.url.pathname.slice(prefix.length)
    : "";
  let parts: string[];
  try {
    parts = raw.split("/").map(decodeURIComponent);
  } catch {
    return new Response("Bad asset path", { status: 400, headers: cors });
  }

  if (parts.length !== 2 || !ALLOWED_TAG.test(parts[0]!) || !ALLOWED_FILE.test(parts[1]!)) {
    return new Response("Bad asset path", { status: 400 });
  }

  const [tag, file] = parts as [string, string];
  const headers = new Headers();
  for (const name of ["range", "if-range", "if-none-match", "if-modified-since"]) {
    const value = event.req.headers.get(name);
    if (value) headers.set(name, value);
  }

  const upstream = await fetch(
    `https://github.com/${REPO}/releases/download/${encodeURIComponent(tag)}/${encodeURIComponent(file)}`,
    { headers, redirect: "follow" },
  );

  const responseHeaders = new Headers(cors);
  for (const name of [
    "accept-ranges",
    "content-length",
    "content-range",
    "content-type",
    "etag",
    "last-modified",
  ]) {
    const value = upstream.headers.get(name);
    if (value) responseHeaders.set(name, value);
  }

  responseHeaders.set(
    "cache-control",
    upstream.ok ? "public, max-age=31536000, immutable" : "no-store",
  );
  responseHeaders.set("cross-origin-resource-policy", "cross-origin");

  return new Response(upstream.body, {
    status: upstream.status,
    statusText: upstream.statusText,
    headers: responseHeaders,
  });
});

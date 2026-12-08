// SPDX-License-Identifier: GPL-3.0-or-later
// www.kappe.pro redirects to https://kappe.pro with the path and query kept. Every other host is served as usual.
export function onRequest(context) {
  const url = new URL(context.request.url);
  if (url.hostname === "www.kappe.pro") {
    url.hostname = "kappe.pro";
    url.protocol = "https:";
    url.port = "";
    return Response.redirect(url.toString(), 301);
  }
  return context.next();
}

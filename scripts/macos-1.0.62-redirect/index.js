const oldPath = "/tokei/Tokei-v1.0.62.dmg";
const fixedURL = "https://dl.lanshuagent.com/tokei/Tokei-v1.0.63.dmg";

export default {
  fetch(request) {
    const u = new URL(request.url);
    if (u.hostname === "dl.lanshuagent.com" && u.pathname === oldPath &&
        (request.method === "GET" || request.method === "HEAD")) {
      return new Response(null, {
        status: 302,
        headers: { Location: fixedURL, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" }
      });
    }
    return fetch(request);
  }
};

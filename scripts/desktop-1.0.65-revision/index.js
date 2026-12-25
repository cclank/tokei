// The original v1.0.65 installers were served with a one-year immutable cache.
// Use a distinct object path for the revised installers. Leave update feeds alone.
const host = "dl.lanshuagent.com";
const revisions = new Map([
  "Tokei-v1.0.65.dmg",
  "Tokei_1.0.65_x64-setup.exe",
  "tokei-desktop_1.0.65_amd64.deb",
].map(name => ["/tokei/" + name, "https://" + host + "/tokei/v1.0.65-r1/" + name]));

export default {
  fetch(request) {
    const url = new URL(request.url);
    const location = revisions.get(url.pathname);
    if (url.origin === "https://" + host && location &&
        (request.method === "GET" || request.method === "HEAD")) {
      return new Response(null, {
        status: 302,
        headers: { Location: location, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" },
      });
    }
    return fetch(request);
  },
};

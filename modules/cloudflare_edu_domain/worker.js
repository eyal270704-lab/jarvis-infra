// Passes a request on to Cloud Run under the host name Cloud Run knows.
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    url.protocol = "https:";
    url.hostname = env.ORIGIN_HOST;

    const onward = new Request(url, request);
    // The app counts failed sign-ins per visitor address and reads it from here.
    onward.headers.set("CF-Connecting-IP", request.headers.get("CF-Connecting-IP") ?? "");
    return fetch(onward, { redirect: "manual" });
  },
};

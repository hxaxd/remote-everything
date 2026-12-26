// DSH prints the login token after its port opens.
function onStart() {
    var m = __stdout.match(/token=([A-Za-z0-9_-]+)/);
    if (!m) {
        return false;
    }
    __state.set("token", m[1]);
    return true;
}

var CANONICAL_HOST = "{{TRUSTED_HOST}}";

function onRequest() {
    __req.setHeader("Host", CANONICAL_HOST);
    ["Origin", "Referer"].forEach(function (header) {
        var value = __req.getHeader(header);
        if (value) {
            __req.setHeader(header, value.replace(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/]+/, "https://" + CANONICAL_HOST));
        }
    });

    // Repeating the token once DSH has issued this session's cookie causes a redirect loop.
    var cookie = __req.getHeader("Cookie");
    var cookieName = __state.get("cookieName");
    var hasCurrentSession = cookieName && cookie.split(";").some(function (part) {
        return part.trim().indexOf(cookieName + "=") === 0;
    });
    if (!hasCurrentSession) {
        __req.setQuery("token", __state.get("token"));
    }
}

function onResponse() {
    var cookie = __resp.getHeader("Set-Cookie");
    var match = cookie.match(/^(dsh-auth-[A-Za-z0-9_-]+)=/);
    if (match) {
        __state.set("cookieName", match[1]);
    }
}

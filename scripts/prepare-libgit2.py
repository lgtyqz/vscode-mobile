"""Preserve a short plain-text error from the Git push HTTP endpoint."""
from pathlib import Path
import sys

path = Path(sys.argv[1]) / "src/libgit2/transports/http.c"
source = path.read_text()
original = """		git_error_set(GIT_ERROR_HTTP, "unexpected http status code: %d", response->status);
		return -1;"""
replacement = """		if (response->status == 403 &&
		    (stream->service == &receive_pack_ls_service || stream->service == &receive_pack_service) &&
		    response->content_type && !strncasecmp(response->content_type, "text/plain", 10)) {
			char detail[513];
			int len = git_http_client_read_body(transport->http_client, detail, sizeof(detail) - 1);
			if (len > 0) {
				for (int i = 0; i < len; i++) {
					unsigned char byte = (unsigned char)detail[i];
					if (byte < 32 || byte == 127)
						detail[i] = ' ';
				}
				detail[len] = '\\0';
				git_error_set(GIT_ERROR_HTTP, "unexpected http status code: %d (%s)",
				              response->status, detail);
				return -1;
			}
		}
""" + original
if replacement not in source:
    if source.count(original) != 1:
        raise SystemExit(f"Expected one HTTP status error handler in {path}")
    path.write_text(source.replace(original, replacement))

#include "PinnedHTTPS.h"

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

typedef struct {
  void *context;
  PinnedHTTPSBody body;
  PinnedHTTPSCancelled cancelled;
  size_t remainingBody;
  size_t remainingHeaders;
  bool exceededLimit;
} PinnedHTTPSTransfer;

static size_t receiveBody(char *bytes, size_t size, size_t count, void *context) {
  PinnedHTTPSTransfer *transfer = context;
  size_t length = size * count;

  if (length > transfer->remainingBody) {
    transfer->exceededLimit = true;
    return CURL_WRITEFUNC_ERROR;
  }

  transfer->remainingBody -= length;
  transfer->body(transfer->context, bytes, length);
  return length;
}

static size_t receiveHeader(char *bytes, size_t size, size_t count, void *context) {
  PinnedHTTPSTransfer *transfer = context;
  size_t length = size * count;

  if (length > transfer->remainingHeaders) {
    transfer->exceededLimit = true;
    return CURL_WRITEFUNC_ERROR;
  }

  transfer->remainingHeaders -= length;
  return length;
}

static int progress(void *context, curl_off_t downloadTotal, curl_off_t downloaded, curl_off_t uploadTotal, curl_off_t uploaded) {
  PinnedHTTPSTransfer *transfer = context;
  return transfer->cancelled(transfer->context);
}

PinnedHTTPSResult pinnedHTTPSPerform(
  const PinnedHTTPSRequest *request, void *context, PinnedHTTPSBody body, PinnedHTTPSHeader header,
  PinnedHTTPSRedirect redirect, PinnedHTTPSCancelled cancelled, long *status
) {
  PinnedHTTPSResult result = PinnedHTTPSFailed;
  CURL *connection = curl_easy_init();
  CURLU *url = curl_url();
  char *host = NULL;
  char *port = NULL;
  char *mapping = NULL;
  struct curl_slist *addresses = NULL;
  PinnedHTTPSTransfer transfer = {
    .context = context, .body = body, .cancelled = cancelled,
    .remainingBody = request->responseLimit, .remainingHeaders = 128 * 1024,
  };

  if (!connection || !url ||
      curl_url_set(url, CURLUPART_URL, request->url, CURLU_DISALLOW_USER) != CURLUE_OK ||
      curl_url_get(url, CURLUPART_HOST, &host, 0) != CURLUE_OK ||
      curl_url_get(url, CURLUPART_PORT, &port, CURLU_DEFAULT_PORT) != CURLUE_OK ||
      strcasecmp(host, request->host) != 0 || strcmp(port, request->port) != 0 ||
      // CURLOPT_RESOLVE reads a leading '-' as removing the entry and '+' as a non-permanent one, so neither would pin.
      host[0] == '-' || host[0] == '+' ||
      asprintf(&mapping, "%s:%s:%s", host, port, request->addresses) < 0 ||
      !(addresses = curl_slist_append(NULL, mapping))) {
    goto cleanup;
  }

  if (curl_easy_setopt(connection, CURLOPT_CURLU, url) ||
      curl_easy_setopt(connection, CURLOPT_RESOLVE, addresses) ||
      curl_easy_setopt(connection, CURLOPT_PROTOCOLS_STR, "https") ||
      curl_easy_setopt(connection, CURLOPT_PROXY, "") ||
      curl_easy_setopt(connection, CURLOPT_FOLLOWLOCATION, 0L) ||
      curl_easy_setopt(connection, CURLOPT_NOSIGNAL, 1L) ||
      curl_easy_setopt(connection, CURLOPT_TIMEOUT_MS, request->timeoutMilliseconds) ||
      curl_easy_setopt(connection, CURLOPT_CUSTOMREQUEST, request->method) ||
      curl_easy_setopt(connection, CURLOPT_HTTPHEADER, request->headers) ||
      curl_easy_setopt(connection, CURLOPT_NOBODY, strcasecmp(request->method, "HEAD") == 0 ? 1L : 0L) ||
      curl_easy_setopt(connection, CURLOPT_ACCEPT_ENCODING, "") ||
      curl_easy_setopt(connection, CURLOPT_WRITEDATA, &transfer) ||
      curl_easy_setopt(connection, CURLOPT_WRITEFUNCTION, receiveBody) ||
      curl_easy_setopt(connection, CURLOPT_HEADERDATA, &transfer) ||
      curl_easy_setopt(connection, CURLOPT_HEADERFUNCTION, receiveHeader) ||
      curl_easy_setopt(connection, CURLOPT_NOPROGRESS, 0L) ||
      curl_easy_setopt(connection, CURLOPT_XFERINFODATA, &transfer) ||
      curl_easy_setopt(connection, CURLOPT_XFERINFOFUNCTION, progress)) {
    goto cleanup;
  }

  if (request->hasBody && (curl_easy_setopt(connection, CURLOPT_POSTFIELDS, request->body ? request->body : "") ||
      curl_easy_setopt(connection, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)request->bodySize))) {
    goto cleanup;
  }

  if (cancelled(context)) {
    goto cleanup;
  }

  if (curl_easy_perform(connection) != CURLE_OK) {
    if (transfer.exceededLimit) {
      result = PinnedHTTPSResponseTooLarge;
    }
    goto cleanup;
  }

  char *location = NULL;

  if (curl_easy_getinfo(connection, CURLINFO_RESPONSE_CODE, status) ||
      curl_easy_getinfo(connection, CURLINFO_REDIRECT_URL, &location)) {
    goto cleanup;
  }

  if (location) {
    redirect(context, location);
  }

  struct curl_header *field = NULL;

  while ((field = curl_easy_nextheader(connection, CURLH_HEADER, -1, field))) {
    header(context, field->name, field->value);
  }

  result = PinnedHTTPSOK;

cleanup:
  curl_easy_cleanup(connection);
  curl_slist_free_all(addresses);
  curl_url_cleanup(url);
  curl_free(host);
  curl_free(port);
  free(mapping);
  return result;
}

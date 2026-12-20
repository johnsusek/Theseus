#ifndef THESEUS_PINNED_HTTPS_H
#define THESEUS_PINNED_HTTPS_H

#include <curl/curl.h>
#include <stdbool.h>

typedef enum {
  PinnedHTTPSOK,
  PinnedHTTPSFailed,
  PinnedHTTPSResponseTooLarge,
} PinnedHTTPSResult;

typedef struct {
  const char *url;
  const char *host;
  const char *port;
  const char *addresses;
  const char *method;
  const struct curl_slist *headers;
  const void *body;
  size_t bodySize;
  bool hasBody;
  size_t responseLimit;
  long timeoutMilliseconds;
} PinnedHTTPSRequest;

typedef void (*PinnedHTTPSBody)(void *, const void *, size_t);
typedef void (*PinnedHTTPSHeader)(void *, const char *, const char *);
typedef void (*PinnedHTTPSRedirect)(void *, const char *);
typedef bool (*PinnedHTTPSCancelled)(void *);

PinnedHTTPSResult pinnedHTTPSPerform(
  const PinnedHTTPSRequest *request, void *context, PinnedHTTPSBody body, PinnedHTTPSHeader header,
  PinnedHTTPSRedirect redirect, PinnedHTTPSCancelled cancelled, long *status
);

#endif

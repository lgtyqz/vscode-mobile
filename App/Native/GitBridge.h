#ifndef MOBILE_WORKSPACE_GIT_BRIDGE_H
#define MOBILE_WORKSPACE_GIT_BRIDGE_H

#include <stddef.h>

int workspace_git(const char *root, int argc, const char *const *argv,
                  const char *origin, const char *username, const char *token,
                  const char *push_authorization, char **output);
void workspace_git_free(char *output);

#endif

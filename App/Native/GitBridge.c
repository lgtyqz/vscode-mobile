#include "GitBridge.h"
#include <git2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char *url;
    const char *username;
    const char *token;
    const char *push_authorization;
    int used;
    const char *push_stage;
    FILE *output;
} RemoteContext;

static git_repository *open_workspace(const char *root) {
    git_repository *repo = NULL;
    if (git_repository_open_ext(&repo, root, GIT_REPOSITORY_OPEN_NO_SEARCH, NULL) < 0)
        return NULL;
    if (git_repository_is_bare(repo) || git_repository_set_workdir(repo, root, 0) < 0) {
        git_repository_free(repo);
        return NULL;
    }
    return repo;
}

static int credentials(git_credential **out, const char *url, const char *name,
                       unsigned int types, void *payload) {
    RemoteContext *context = payload;
    (void)name;
    if (!context->token || !context->url || strcmp(url, context->url) || context->used++)
        return GIT_EAUTH;
    if (!(types & GIT_CREDENTIAL_USERPASS_PLAINTEXT))
        return GIT_EAUTH;
    return git_credential_userpass_plaintext_new(out, context->username, context->token);
}

static int push_negotiation(const git_push_update **updates, size_t count, void *payload) {
    (void)updates;
    (void)count;
    RemoteContext *context = payload;
    context->push_stage = "uploading commits and updating the remote branch";
    return 0;
}

static int push_status(const char *ref, const char *message, void *payload) {
    if (!message) return 0;
    RemoteContext *context = payload;
    fprintf(context->output, "Remote rejected %s: %s\n", ref, message);
    return GIT_EUSER;
}

static git_fetch_options fetch_options(RemoteContext *context) {
    git_fetch_options opts = GIT_FETCH_OPTIONS_INIT;
    opts.callbacks.credentials = credentials;
    opts.callbacks.payload = context;
    opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE;
    return opts;
}

static int status(git_repository *repo, FILE *out, int quiet) {
    git_status_options options = GIT_STATUS_OPTIONS_INIT;
    options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS;
    git_status_list *list = NULL;
    int rc = git_status_list_new(&list, repo, &options);
    if (rc < 0) return rc;
    size_t count = git_status_list_entrycount(list);
    for (size_t i = 0; !quiet && i < count; i++) {
        const git_status_entry *entry = git_status_byindex(list, i);
        const git_diff_delta *delta = entry->index_to_workdir ? entry->index_to_workdir : entry->head_to_index;
        char index = ' ', work = ' ';
        if (entry->status & GIT_STATUS_INDEX_NEW) index = 'A';
        else if (entry->status & GIT_STATUS_INDEX_DELETED) index = 'D';
        else if (entry->status & GIT_STATUS_INDEX_MODIFIED) index = 'M';
        else if (entry->status & GIT_STATUS_INDEX_RENAMED) index = 'R';
        else if (entry->status & GIT_STATUS_INDEX_TYPECHANGE) index = 'T';
        if (entry->status & GIT_STATUS_WT_NEW) index = work = '?';
        else if (entry->status & GIT_STATUS_WT_DELETED) work = 'D';
        else if (entry->status & GIT_STATUS_WT_MODIFIED) work = 'M';
        else if (entry->status & GIT_STATUS_WT_RENAMED) work = 'R';
        else if (entry->status & GIT_STATUS_WT_TYPECHANGE) work = 'T';
        if (entry->status & GIT_STATUS_CONFLICTED) index = work = 'U';
        if (delta) fprintf(out, "%c%c %s\n", index, work, delta->new_file.path);
    }
    git_status_list_free(list);
    if (quiet && count) {
        fprintf(out, "Commit or remove local changes before switching or pulling.\n");
        return GIT_EUSER;
    }
    return 0;
}

static int diff_line(const git_diff_delta *delta, const git_diff_hunk *hunk,
                     const git_diff_line *line, void *payload) {
    (void)delta;
    (void)hunk;
    FILE *out = payload;
    if (ftell(out) > 1024 * 1024) return GIT_EUSER;
    if (line->origin == '+' || line->origin == '-' || line->origin == ' ')
        fputc(line->origin, out);
    fwrite(line->content, 1, line->content_len, out);
    return 0;
}

static int diff(git_repository *repo, int staged, const char *path, FILE *out) {
    git_diff *changes = NULL;
    git_tree *tree = NULL;
    git_object *object = NULL;
    git_diff_options options = GIT_DIFF_OPTIONS_INIT;
    if (path) {
        options.flags = GIT_DIFF_DISABLE_PATHSPEC_MATCH;
        options.pathspec.strings = (char **)&path;
        options.pathspec.count = 1;
    }
    int rc;
    if (staged) {
        rc = git_revparse_single(&object, repo, "HEAD^{tree}");
        if (!rc) tree = (git_tree *)object;
        else if (!git_repository_head_unborn(repo)) return rc;
        rc = git_diff_tree_to_index(&changes, repo, tree, NULL, &options);
    } else {
        rc = git_diff_index_to_workdir(&changes, repo, NULL, &options);
    }
    if (!rc) {
        rc = git_diff_print(changes, GIT_DIFF_FORMAT_PATCH, diff_line, out);
        if (rc == GIT_EUSER) fprintf(out, "\nDiff output limit reached.\n");
    }
    git_diff_free(changes);
    git_object_free(object);
    return rc;
}

static void review_path(FILE *out, const git_diff_file *file) {
    if (!file->mode) return;
    for (const unsigned char *byte = (const unsigned char *)file->path; *byte; byte++)
        fprintf(out, "%02x", (unsigned int)*byte);
}

static int reviewable_mode(uint16_t mode) {
    return !mode || mode == GIT_FILEMODE_BLOB || mode == GIT_FILEMODE_BLOB_EXECUTABLE;
}

static int review(git_repository *repo, FILE *out) {
    git_object *head = NULL;
    git_tree *tree = NULL;
    git_diff *changes = NULL;
    git_diff_options options = GIT_DIFF_OPTIONS_INIT;
    options.flags = GIT_DIFF_INCLUDE_UNTRACKED | GIT_DIFF_RECURSE_UNTRACKED_DIRS | GIT_DIFF_INCLUDE_TYPECHANGE;
    int rc = git_revparse_single(&head, repo, "HEAD^{commit}");
    if (!rc) rc = git_commit_tree(&tree, (git_commit *)head);
    else if (git_repository_head_unborn(repo) == 1) rc = 0;
    if (!rc) rc = git_diff_tree_to_workdir(&changes, repo, tree, &options);
    if (!rc && head) {
        git_diff_find_options find = GIT_DIFF_FIND_OPTIONS_INIT;
        find.flags = GIT_DIFF_FIND_RENAMES | GIT_DIFF_FIND_FOR_UNTRACKED;
        find.rename_limit = 200;
        rc = git_diff_find_similar(changes, &find);
    }
    if (!rc) {
        char revision[GIT_OID_HEXSZ + 1];
        fprintf(out, "%s\n", head ? git_oid_tostr(revision, sizeof(revision), git_object_id(head)) : "-");
        for (size_t i = 0; i < git_diff_num_deltas(changes); i++) {
            const git_diff_delta *delta = git_diff_get_delta(changes, i);
            char status = delta->status == GIT_DELTA_UNTRACKED ? 'A' : git_diff_status_char(delta->status);
            fprintf(out, "%c\t%d\t", status, reviewable_mode(delta->old_file.mode) && reviewable_mode(delta->new_file.mode));
            if (status != 'A') review_path(out, &delta->old_file);
            fputc('\t', out);
            if (status != 'D') review_path(out, &delta->new_file);
            fputc('\n', out);
        }
    }
    git_diff_free(changes);
    git_tree_free(tree);
    git_object_free(head);
    return rc;
}

static int add(git_repository *repo, int count, const char *const *paths) {
    git_index *index = NULL;
    int rc = git_repository_index(&index, repo);
    if (rc < 0) return rc;
    for (int i = 0; !rc && i < count; i++) {
        const char *path = paths[i];
        git_strarray specs = { (char **)&path, 1 };
        if (!strcmp(path, ".")) {
            rc = git_index_update_all(index, NULL, NULL, NULL);
            if (!rc) rc = git_index_add_all(index, NULL, 0, NULL, NULL);
        } else {
            rc = git_index_update_all(index, &specs, NULL, NULL);
            if (!rc) rc = git_index_add_all(index, &specs,
                                           GIT_INDEX_ADD_DISABLE_PATHSPEC_MATCH | GIT_INDEX_ADD_CHECK_PATHSPEC,
                                           NULL, NULL);
        }
    }
    if (!rc) rc = git_index_write(index);
    git_index_free(index);
    return rc;
}

static int commit(git_repository *repo, const char *message, FILE *out) {
    git_index *index = NULL;
    git_commit *parent = NULL;
    git_signature *signature = NULL;
    git_tree *tree = NULL;
    git_oid tree_id, id, head;
    int rc = git_signature_default(&signature, repo);
    if (rc < 0) fprintf(out, "Set git config user.name and git config user.email first.\n");
    if (!rc) rc = git_repository_index(&index, repo);
    if (!rc) rc = git_index_write_tree(&tree_id, index);
    if (!rc) rc = git_tree_lookup(&tree, repo, &tree_id);
    if (!rc) {
        rc = git_reference_name_to_id(&head, repo, "HEAD");
        if (!rc) rc = git_commit_lookup(&parent, repo, &head);
        else if (git_repository_head_unborn(repo) == 1) rc = 0;
    }
    if (!rc && parent && git_oid_equal(&tree_id, git_commit_tree_id(parent))) {
        fprintf(out, "Nothing staged to commit.\n");
        rc = GIT_EUSER;
    }
    if (!rc) rc = git_commit_create_v(&id, repo, "HEAD", signature, signature, NULL,
                                      message, tree, parent ? 1 : 0, parent);
    if (!rc) fprintf(out, "[%.8s] %s\n", git_oid_tostr_s(&id), message);
    git_tree_free(tree);
    git_signature_free(signature);
    git_index_free(index);
    git_commit_free(parent);
    return rc;
}

static int log_commits(git_repository *repo, FILE *out) {
    git_revwalk *walk = NULL;
    git_oid id;
    int rc = git_revwalk_new(&walk, repo);
    if (!rc) rc = git_revwalk_push_head(walk);
    for (int n = 0; !rc && n < 30; n++) {
        rc = git_revwalk_next(&id, walk);
        if (rc == GIT_ITEROVER) { rc = 0; break; }
        if (rc < 0) break;
        git_commit *item = NULL;
        rc = git_commit_lookup(&item, repo, &id);
        if (!rc) {
            const char *summary = git_commit_summary(item);
            fprintf(out, "%.8s %s\n", git_oid_tostr_s(&id), summary ? summary : "");
        }
        git_commit_free(item);
    }
    git_revwalk_free(walk);
    return rc;
}

static int branches(git_repository *repo, const char *name, FILE *out) {
    int rc;
    if (name) {
        git_object *head = NULL;
        git_reference *branch = NULL;
        rc = git_revparse_single(&head, repo, "HEAD^{commit}");
        if (!rc) rc = git_branch_create(&branch, repo, name, (git_commit *)head, 0);
        git_reference_free(branch);
        git_object_free(head);
        return rc;
    }
    git_branch_iterator *iterator = NULL;
    rc = git_branch_iterator_new(&iterator, repo, GIT_BRANCH_LOCAL);
    if (rc < 0) return rc;
    git_reference *branch;
    git_branch_t type;
    while (!(rc = git_branch_next(&branch, &type, iterator))) {
        fprintf(out, "%c %s\n", git_branch_is_head(branch) == 1 ? '*' : ' ',
                git_reference_shorthand(branch));
        git_reference_free(branch);
    }
    git_branch_iterator_free(iterator);
    return rc == GIT_ITEROVER ? 0 : rc;
}

static int switch_branch(git_repository *repo, const char *name, FILE *out) {
    git_reference *branch = NULL;
    git_object *target = NULL;
    int rc = git_branch_lookup(&branch, repo, name, GIT_BRANCH_LOCAL);
    if (!rc && git_branch_is_head(branch) != 1) {
        rc = status(repo, out, 1);
        if (!rc) rc = git_reference_peel(&target, branch, GIT_OBJECT_COMMIT);
        git_checkout_options opts = GIT_CHECKOUT_OPTIONS_INIT;
        opts.checkout_strategy = GIT_CHECKOUT_SAFE;
        if (!rc) rc = git_checkout_tree(repo, target, &opts);
        if (!rc) rc = git_repository_set_head(repo, git_reference_name(branch));
        if (rc < 0 && target) git_checkout_head(repo, &opts);
    }
    if (!rc) fprintf(out, "On branch %s\n", name);
    git_object_free(target);
    git_reference_free(branch);
    return rc;
}

static int fast_forward(git_repository *repo, FILE *out) {
    git_reference *head = NULL, *upstream = NULL;
    git_object *target = NULL;
    git_transaction *transaction = NULL;
    int rc = git_repository_head(&head, repo);
    if (!rc && !git_reference_is_branch(head)) rc = GIT_EINVALIDSPEC;
    if (!rc) {
        rc = git_branch_upstream(&upstream, head);
        if (rc == GIT_ENOTFOUND) {
            char remote_ref[1024];
            int len = snprintf(remote_ref, sizeof(remote_ref), "refs/remotes/origin/%s",
                               git_reference_shorthand(head));
            if (len < 0 || len >= sizeof(remote_ref)) rc = GIT_EINVALIDSPEC;
            else rc = git_reference_lookup(&upstream, repo, remote_ref);
        }
    }
    if (!rc) {
        const git_oid *from = git_reference_target(head);
        const git_oid *to = git_reference_target(upstream);
        if (git_oid_equal(from, to) || git_graph_descendant_of(repo, from, to) == 1) {
            fprintf(out, "Already up to date.\n");
        } else {
            int descendant = git_graph_descendant_of(repo, to, from);
            if (descendant == 0) {
                fprintf(out, "Cannot fast-forward this branch.\n");
                rc = GIT_EUSER;
            } else if (descendant < 0) {
                rc = descendant;
            } else {
                rc = status(repo, out, 1);
                if (!rc) rc = git_reference_peel(&target, upstream, GIT_OBJECT_COMMIT);
                if (!rc) rc = git_transaction_new(&transaction, repo);
                if (!rc) rc = git_transaction_lock_ref(transaction, git_reference_name(head));
                if (!rc) rc = git_transaction_set_target(transaction, git_reference_name(head), to, NULL, "pull: fast-forward");
                git_checkout_options options = GIT_CHECKOUT_OPTIONS_INIT;
                options.checkout_strategy = GIT_CHECKOUT_SAFE;
                if (!rc) rc = git_checkout_tree(repo, target, &options);
                if (!rc) {
                    rc = git_transaction_commit(transaction);
                    if (rc < 0) git_checkout_head(repo, &options);
                    else fprintf(out, "Fast-forwarded to %.8s\n", git_oid_tostr_s(to));
                }
            }
        }
    }
    git_transaction_free(transaction);
    git_object_free(target);
    git_reference_free(upstream);
    git_reference_free(head);
    return rc;
}

static int push(git_repository *repo, git_remote *remote, RemoteContext *context) {
    git_reference *head = NULL;
    int rc = git_repository_head(&head, repo);
    if (!rc && !git_reference_is_branch(head)) rc = GIT_EINVALIDSPEC;
    if (!rc) {
        const char *name = git_reference_name(head);
        char refspec[2048];
        int len = snprintf(refspec, sizeof(refspec), "%s:%s", name, name);
        if (len < 0 || len >= sizeof(refspec)) rc = GIT_EINVALIDSPEC;
        else {
            char *spec = refspec;
            git_strarray specs = { &spec, 1 };
            git_push_options opts = GIT_PUSH_OPTIONS_INIT;
            /* Some HTTPS servers reject anonymous push discovery with 403
             * before the credentials callback has a chance to run. */
            char *authorization = (char *)context->push_authorization;
            if (authorization)
                opts.custom_headers = (git_strarray){ &authorization, 1 };
            else
                opts.callbacks.credentials = credentials;
            opts.callbacks.push_negotiation = push_negotiation;
            opts.callbacks.push_update_reference = push_status;
            opts.callbacks.payload = context;
            opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE;
            context->push_stage = "opening the push connection and discovering remote refs";
            rc = git_remote_push(remote, &specs, &opts);
            if (rc < 0) fprintf(context->output, "Push of %s failed while %s.\n", name, context->push_stage);
            if (!rc) fprintf(context->output, "Pushed %s\n", git_reference_shorthand(head));
        }
    }
    git_reference_free(head);
    return rc;
}

static int config(git_repository *repo, const char *key, const char *value) {
    if (strcmp(key, "user.name") && strcmp(key, "user.email")) return GIT_EINVALIDSPEC;
    git_config *cfg = NULL, *local = NULL;
    int rc = git_repository_config(&cfg, repo);
    if (!rc) rc = git_config_open_level(&local, cfg, GIT_CONFIG_LEVEL_LOCAL);
    if (!rc) rc = git_config_set_string(local, key, value);
    git_config_free(local);
    git_config_free(cfg);
    return rc;
}

static int run(const char *root, int argc, const char *const *argv,
               RemoteContext *context, FILE *out) {
    if (!argc) return GIT_EINVALIDSPEC;
    git_repository *repo = NULL;
    int rc = GIT_EINVALIDSPEC;
    const char *cmd = argv[0];
    if (!strcmp(cmd, "clone") && argc == 2 && context->url && !strcmp(argv[1], context->url)) {
        git_clone_options options = GIT_CLONE_OPTIONS_INIT;
        options.fetch_opts = fetch_options(context);
        rc = git_clone(&repo, argv[1], root, &options);
        git_repository_free(repo);
        return rc;
    }
    if (!strcmp(cmd, "init") && argc == 1) {
        git_repository_init_options opts = GIT_REPOSITORY_INIT_OPTIONS_INIT;
        opts.initial_head = "main";
        rc = git_repository_init_ext(&repo, root, &opts);
        git_repository_free(repo);
        if (!rc) fprintf(out, "Initialized Git repository.\n");
        return rc;
    }
    repo = open_workspace(root);
    if (!repo) return GIT_ENOTFOUND;

    if (!strcmp(cmd, "status") && (argc == 1 || (argc == 2 && !strcmp(argv[1], "--short")))) {
        rc = status(repo, out, 0);
    } else if (!strcmp(cmd, "review") && argc == 1) {
        rc = review(repo, out);
    } else if (!strcmp(cmd, "diff")) {
        int staged = argc > 1 && (!strcmp(argv[1], "--staged") || !strcmp(argv[1], "--cached"));
        int offset = staged ? 2 : 1;
        if (argc > offset && !strcmp(argv[offset], "--")) offset++;
        if (argc <= offset + 1) rc = diff(repo, staged, argc > offset ? argv[offset] : NULL, out);
    } else if (!strcmp(cmd, "add") && argc > 1) {
        int all = !strcmp(argv[1], "-A") || !strcmp(argv[1], "--all");
        int offset = all ? 2 : 1;
        if (argc > offset && !strcmp(argv[offset], "--")) offset++;
        if (argc > offset) {
            rc = add(repo, argc - offset, argv + offset);
        } else if (all) {
            const char *root_path[] = { "." };
            rc = add(repo, 1, root_path);
        }
    } else if (!strcmp(cmd, "commit") && argc == 3 && !strcmp(argv[1], "-m") && argv[2][0]) {
        rc = commit(repo, argv[2], out);
    } else if (!strcmp(cmd, "log") && (argc == 1 || (argc == 2 && !strcmp(argv[1], "--oneline")))) {
        rc = log_commits(repo, out);
    } else if (!strcmp(cmd, "branch") && argc <= 2) {
        rc = branches(repo, argc == 2 ? argv[1] : NULL, out);
    } else if (!strcmp(cmd, "switch") && argc == 2) {
        rc = switch_branch(repo, argv[1], out);
    } else if (!strcmp(cmd, "config") && argc == 3) {
        rc = config(repo, argv[1], argv[2]);
    } else if (!strcmp(cmd, "remote") && argc == 4 && !strcmp(argv[1], "add") &&
               !strcmp(argv[2], "origin") && !strncmp(argv[3], "https://", 8)) {
        git_remote *remote = NULL;
        rc = git_remote_create(&remote, repo, "origin", argv[3]);
        git_remote_free(remote);
    } else if (!strcmp(cmd, "remote") && argc >= 4 && !strcmp(argv[1], "set-url")) {
        if (argc == 4 && !strcmp(argv[2], "origin") && !strncmp(argv[3], "https://", 8))
            rc = git_remote_set_url(repo, "origin", argv[3]);
        if (argc == 5 && !strcmp(argv[2], "--push") && !strcmp(argv[3], "origin") && !strncmp(argv[4], "https://", 8))
            rc = git_remote_set_pushurl(repo, "origin", argv[4]);
    } else if (!strcmp(cmd, "remote") && ((argc == 2 && !strcmp(argv[1], "-v")) ||
               (argc == 4 && !strcmp(argv[1], "get-url") && !strcmp(argv[2], "--push") && !strcmp(argv[3], "origin")))) {
        git_remote *remote = NULL;
        rc = git_remote_lookup(&remote, repo, "origin");
        if (!rc) {
            const char *url = argc == 4 ? git_remote_pushurl(remote) : NULL;
            fprintf(out, "%s", url ? url : git_remote_url(remote));
        }
        git_remote_free(remote);
    } else if (context->url && (argc == 1 || (argc == 2 && !strcmp(argv[1], "origin")) ||
                               (argc == 2 && !strcmp(cmd, "pull") && !strcmp(argv[1], "--ff-only")))) {
        git_remote *remote = NULL;
        if (!strcmp(cmd, "fetch") || !strcmp(cmd, "pull") || !strcmp(cmd, "push")) {
            rc = git_remote_lookup(&remote, repo, "origin");
            const char *configured = !rc ? (!strcmp(cmd, "push") ? git_remote_pushurl(remote) : git_remote_url(remote)) : NULL;
            if (!rc && !configured) configured = git_remote_url(remote);
            if (!rc && (!configured || strcmp(configured, context->url))) rc = GIT_EINVALIDSPEC;
            if (!rc && !strcmp(cmd, "push")) {
                rc = push(repo, remote, context);
            } else if (!rc) {
                git_fetch_options opts = fetch_options(context);
                rc = git_remote_fetch(remote, NULL, &opts, NULL);
                if (!rc && !strcmp(cmd, "pull")) rc = fast_forward(repo, out);
                else if (!rc) fprintf(out, "Fetched origin.\n");
            }
            git_remote_free(remote);
        }
    }
    git_repository_free(repo);
    return rc;
}

int workspace_git(const char *root, int argc, const char *const *argv,
                  const char *origin, const char *username, const char *token,
                  const char *push_authorization, char **output) {
    size_t len = 0;
    *output = NULL;
    FILE *stream = open_memstream(output, &len);
    if (!stream) return -1;
    git_libgit2_init();
    RemoteContext context = {
        .url = origin, .username = username, .token = token,
        .push_authorization = push_authorization, .output = stream
    };
    int rc = run(root, argc, argv, &context, stream);
    if (rc < 0 && rc != GIT_EUSER) {
        const git_error *error = git_error_last();
        if (rc == GIT_EINVALIDSPEC) fprintf(stream, "Unsupported Git command or arguments. Type help.\n");
        else if (rc == GIT_EAUTH) {
            fprintf(stream, "HTTPS authentication failed. Check the Git host under Settings → Credentials.\n");
            if (context.push_stage && error && error->message) fprintf(stream, "Git: %s\n", error->message);
        }
        else if (error && error->message) fprintf(stream, "Git: %s\n", error->message);
        else fprintf(stream, "Git failed (%d).\n", rc);
    }
    git_libgit2_shutdown();
    fclose(stream);
    return rc;
}

void workspace_git_free(char *output) {
    free(output);
}

int workspace_git_blob(const char *root, const char *revision, const char *path,
                       size_t limit, size_t *size, char **bytes) {
    git_libgit2_init();
    git_repository *repo = open_workspace(root);
    git_commit *commit = NULL;
    git_tree *tree = NULL;
    git_tree_entry *entry = NULL;
    git_odb *odb = NULL;
    git_blob *blob = NULL;
    git_oid id;
    *size = 0;
    if (bytes) *bytes = NULL;
    int rc = repo ? git_oid_fromstr(&id, revision) : GIT_ENOTFOUND;
    if (!rc) rc = git_commit_lookup(&commit, repo, &id);
    if (!rc) rc = git_commit_tree(&tree, commit);
    if (!rc) rc = git_tree_entry_bypath(&entry, tree, path);
    if (!rc && !reviewable_mode(git_tree_entry_filemode(entry))) rc = GIT_ENOTFOUND;
    if (!rc) rc = git_repository_odb(&odb, repo);
    git_object_t type;
    if (!rc) rc = git_odb_read_header(size, &type, odb, git_tree_entry_id(entry));
    if (!rc && type != GIT_OBJECT_BLOB) rc = GIT_ENOTFOUND;
    if (!rc && *size > limit) rc = GIT_EBUFS;
    if (!rc && bytes && *size) {
        rc = git_blob_lookup(&blob, repo, git_tree_entry_id(entry));
        if (!rc) {
            *bytes = malloc(*size);
            if (*bytes) memcpy(*bytes, git_blob_rawcontent(blob), *size);
            else rc = GIT_ERROR;
        }
    }
    git_blob_free(blob);
    git_odb_free(odb);
    git_tree_entry_free(entry);
    git_tree_free(tree);
    git_commit_free(commit);
    git_repository_free(repo);
    git_libgit2_shutdown();
    return rc;
}

// race: signs two app folders at the same time from two threads in one process, many rounds, to show what zsign
// state concurrent signing would share (signing sibling bundles in parallel amounts to this). Run by tsan.sh.
//   race P12 PASSWORD PROFILE DIR_A DIR_B ROUNDS
#include "zsign_api.h"
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
int main(int argc, char** argv) {
    if (argc < 7) { fprintf(stderr, "usage: race P12 PASSWORD PROFILE DIR_A DIR_B ROUNDS\n"); return 2; }
    int rounds = atoi(argv[6]); int fails = 0;
    for (int r = 0; r < rounds; r++) {
        int rc[2] = {0, 0};
        auto job = [&](int k) {
            zs_sign_request q; memset(&q, 0, sizeof(q));
            q.app_path = argv[4 + k]; q.p12_path = argv[1]; q.password = argv[2]; q.profile_path = argv[3]; q.strict = 1;
            zs_error e; rc[k] = zs_sign(&q, &e);
            if (rc[k]) fprintf(stderr, "round %d app %d: %s\n", r, k, e.reason);
        };
        std::thread a(job, 0), b(job, 1); a.join(); b.join();
        fails += (rc[0] != 0) + (rc[1] != 0);
    }
    printf("rounds %d, sign failures %d\n", rounds, fails);
    return 0;
}

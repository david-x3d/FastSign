# Host (Linux) build of FastSign's zsign library and a small CLI over the same C API the app uses.
#   scripts/build-openssl.sh --host   (once: static OpenSSL 3.5.10 in .ios-cache/openssl-host/out)
#   make -C tools/zsign-linux -j5     (OUT=DIR builds elsewhere, EXTRA adds compiler flags)
ROOT := $(abspath ../..)
ZS := $(ROOT)/FastSign/Sources/ZSign
OSSL ?= $(ROOT)/.ios-cache/openssl-host/out
OUT ?= $(ROOT)/.ios-cache/zsign-linux

CXX ?= g++
CC ?= gcc
FLAGS := -O2 -w -I$(ZS)/include -I$(ZS)/upstream -I$(ZS)/upstream/common -I$(OSSL)/include -DZSIGN_VERSION=1.1.3-fastsign -MMD -MP $(EXTRA)
CXXFLAGS := -std=c++17 $(FLAGS)
CFLAGS := $(FLAGS)

CPP := $(wildcard $(ZS)/upstream/*.cpp) $(wildcard $(ZS)/upstream/common/*.cpp) $(ZS)/zsign_api.cpp
C := $(ZS)/upstream/third-party/minizip/ioapi.c $(ZS)/upstream/third-party/minizip/zip.c $(ZS)/upstream/third-party/minizip/unzip.c
OBJS := $(patsubst $(ZS)/%,$(OUT)/obj/%.o,$(CPP) $(C)) $(OUT)/obj/main.cpp.o

$(OUT)/fszsign: $(OBJS)
	$(CXX) -o $@ $^ $(OSSL)/lib/libcrypto.a -lz -lpthread -ldl

$(OUT)/obj/%.cpp.o: $(ZS)/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@
$(OUT)/obj/%.c.o: $(ZS)/%.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@
$(OUT)/obj/main.cpp.o: main.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

clean:
	rm -rf $(OUT)
-include $(OBJS:.o=.d)

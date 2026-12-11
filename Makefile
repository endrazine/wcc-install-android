# wcc-install-android — reproducible Android (Bionic) build of WCC/wsh.
#
#   make WCC_SRC=/path/to/wcc        build arm64 + arm32 from a local checkout
#   make                             build from the remote WCC branch
#   make ABIS=arm64 WCC_SRC=...      build one ABI only
#   make shell                       bash inside the container (same cache)
#   make clean                       remove ./out
#   make distclean                   also drop the cached deps
#
IMAGE    ?= wcc-android
OUT      ?= $(CURDIR)/out
ABIS     ?= arm64 arm32
NO_STRIP ?=

# Local vs remote source:
#   WCC_SRC set  -> build that checkout (WCC_REF=HEAD = working tree, no commit)
#   WCC_SRC unset-> clone WCC_REPO at WCC_REF (use a real branch for release)
WCC_SRC  ?=
WCC_REPO ?= https://github.com/endrazine/wcc.git
WCC_REF  ?= HEAD

# persistent dep cache shared across ABIs
CACHE_VOL ?= wcc-android-cache

.PHONY: all image build shell clean distclean
all: build

image:
	docker build -t $(IMAGE) .

build: image
	mkdir -p $(OUT)
	docker run --rm \
	  $(if $(WCC_SRC),-v $(abspath $(WCC_SRC)):/wcc:ro -e WCC_SRC=/wcc,-e WCC_REPO=$(WCC_REPO)) \
	  -e WCC_REF=$(WCC_REF) -e ABIS="$(ABIS)" -e NO_STRIP="$(NO_STRIP)" \
	  -v $(CACHE_VOL):/work/cache -v $(OUT):/out $(IMAGE)
	@echo ">> binaries in $(OUT)"

shell: image
	docker run --rm -it \
	  -v $(CACHE_VOL):/work/cache -v $(OUT):/out --entrypoint /bin/bash $(IMAGE)

clean:
	rm -rf $(OUT)

distclean: clean
	-docker volume rm $(CACHE_VOL)

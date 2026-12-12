#!/usr/bin/env bash

#testml multi arch build using buildx

#Variables
localDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
DKRFILE=${localDir}/Dockerfile
ARCHI=$(dpkg --print-architecture)
IMAGE=nordlynx-transmission
DUSER=edgd1er
[[ "${ARCHI}" != "armhf" ]] && isMultiArch=$(docker buildx ls | grep -c amd-arm)
aptCacher=
aptCacher="192.168.53.212"
#aptCacher=$(ip route get 1 | awk '{print $7}')
PROGRESS=plain #text auto plain
PROGRESS=auto  #text auto plain
CACHE=""
#CACHE="--no-cache"
WHERE="--load"
#TBT_VERSION=3.00
#TBT_VERSION=4.0.6 #old bookworm
TBT_VERSION=4.1.5
#TBT_VERSION=dev # 4.2.x
NODEVERSION=26
DEB=1 # 0=from repo, 1=from .deb
#Default build
BASE_IMAGE=debian:13-slim
CODENAME=trixie

#exit on error
set -e -u -o pipefail

#fonctions
enableMultiArch() {
  docker run --rm --privileged multiarch/qemu-user-static --reset -p yes
  [[ 0 -ne $(docker buildx ls | grep -c amd-arm) ]] && docker buildx rm amd-arm || true
  docker buildx create --use --name amd-arm --driver=docker-container --driver-opt image=moby/buildkit:master --platform=linux/amd64,linux/arm64,linux/386,linux/arm/v7,linux/arm/v6 #--attest type=provenance,mode=min
  docker buildx inspect --bootstrap amd-arm
}

usage() {
  echo -e "script:\t${0}\n"
  echo -e "-a\tbuild for all plateforms"
  echo -e "-c\tBuild image"
  echo -e "-p\tBuild packages (transmission client)"
  echo -e "-d\tUse debian trixie to build packages (transmission client)"
  echo -e "-u\tUse ubuntu resolute to build packages (transmission client)"
}

build_package() {
  local DKRFILE_CLIENT=${localDir}/Dockerfile_client
  if [[ -n ${CODENAME} ]]; then DKRFILE_CLIENT=${localDir}/Dockerfile_client_${CODENAME} ; fi
  [[ ! -f ${DKRFILE_CLIENT} ]] && echo "${DKRFILE_CLIENT} no found. Exiting" && exit || true
  echo "generating debian package for ${PTF} in ${TBT_VERSION} version on ${CODENAME}, Dockerfile is $(basename ${DKRFILE_CLIENT})"
  #get transmission source if not present
  if [[ ! -f transmission-${TBT_VERSION}.tar.xz ]] && [[ "dev" != ${TBT_VERSION} ]]; then
    wget -O transmission-${TBT_VERSION}.tar.xz https://github.com/transmission/transmission/releases/download/${TBT_VERSION}/transmission-${TBT_VERSION}.tar.xz
  fi
  date
  #generate bake file from current variables
  BAKE_FILE=bake_package.json
  NOCACHE="false"
  [[ -n "${CACHE}" ]] && NOCACHE="true"
  cat > ${BAKE_FILE} <<EOF
{
  "target": {
    "package": {
      "context": ".",
      "dockerfile": "${DKRFILE_CLIENT}",
      "platforms": ["${PTF}"],
      "no-cache": ${NOCACHE},
      "args": {
        "BASE_IMAGE": "${BASE_IMAGE}",
        "CODENAME": "${CODENAME}",
        "TBT_VERSION": "${TBT_VERSION}",
        "NODEVERSION": "${NODEVERSION}",
        "aptCacher": "${aptCacher}"
      },
      "provenance": false,
      "output": [{ "type": "local", "dest": "out" }]
    }
  }
}
EOF
  #build the package deliverable using the generated bake file
  docker buildx bake --builder=amd-arm --progress ${PROGRESS} -f ${BAKE_FILE} package
  find out/ -mindepth 2 -path "*linux_*" -type f -print -exec mv {} out/ \;
  date
}

build_container() {
  #enable multi arch build framework
  if [[ ${CODENAME} =~ bookworm ]]; then DKRFILE_CLIENT=${localDir}/Dockerfile_client_bookworm ; fi
  echo -e "building $TAG, name $NAME using cache $CACHE and apt cache $aptCacher for ${PTF} in ${TBT_VERSION}, codename ${CODENAME}"
  #generate bake file from current variables
  BAKE_FILE=bake_container.json
  NOCACHE="false"
  [[ -n "${CACHE}" ]] && NOCACHE="true"
  OUTPUT='{ "type": "docker" }'
  [[ "${WHERE}" == "--push" ]] && OUTPUT='{ "type": "image", "push": true }'
  cat > ${BAKE_FILE} <<EOF
{
  "target": {
    "container": {
      "context": ".",
      "dockerfile": "${DKRFILE}",
      "platforms": ["${PTF}"],
      "no-cache": ${NOCACHE},
      "args": {
        "TBT_VERSION": "${TBT_VERSION}",
        "NODEVERSION": "${NODEVERSION}",
        "aptCacher": "${aptCacher}",
        "CODENAME": "${CODENAME}",
        "DEB": "${DEB}"
      },
      "tags": ["${TAG}"],
      "provenance": false,
      "output": [${OUTPUT}]
    }
  }
}
EOF
  #build the image deliverable using the generated bake file
  docker buildx bake --builder=amd-arm --progress ${PROGRESS} -f ${BAKE_FILE} container
  #done
  docker manifest inspect $TAG #| grep -E "architecture|variant"
}

#Main
[[ "$HOSTNAME" != phoebe ]] && aptCacher=""
[[ ! -f ${DKRFILE} ]] && echo -e "\nError, Dockerfile is not found\n" && exit 1

WHERE="--push"
#CACHE="--no-cache"

NAME=${DUSER}/${IMAGE}
case "${TBT_VERSION}" in
  3.00)
    TAG="${DUSER}/${IMAGE}:v3"
    ;;
  dev)
    TAG="${DUSER}/${IMAGE}:dev"
    ;;
  4.1.2|4.1.3|4.1.4|4.1.5)
    TAG="${DUSER}/${IMAGE}:v4"
    ;;
  4.2.0)
    TAG="${DUSER}/${IMAGE}:dev"
    ;;
esac

#état mémorisé pendant le parsing (phase 1)
VERBOSE=0
DO_ALL=0
DO_CONTAINER=0
DO_PACKAGE=0

# Phase 1 : parse toutes les options et mémorise l'état, sans exécuter aucune action
# c= container, p=package
while getopts "adh?vpcu" opt; do
  case "$opt" in
  v)
    VERBOSE=1
    ;;
  d)
    BASE_IMAGE=debian:13-slim
    CODENAME=trixie
    ;;
  u)
    BASE_IMAGE=ubuntu:26.04
    CODENAME=resolute
    ;;
  a)
    DO_ALL=1
    ;;
  c)
    DO_CONTAINER=1
    ;;
  p)
    DO_PACKAGE=1
    ;;
  h | \?)
    usage
    exit 0
    ;;
  *) ;;
  esac
done

if [[ ${VERBOSE} -eq 1 ]]; then
  echo verbose mode
  set -x
fi

# Phase 2 : calcule la plateforme cible à partir de l'état mémorisé
#default build for rpi4
PTF=linux/arm64
#build amd64 if
if [ "${ARCHI}" == "amd64" ]; then
  PTF=linux/amd64
fi
if [[ ${DO_ALL} -eq 1 ]]; then
  PTF=linux/arm64/v8
  #build multi arch images
  if [ "${ARCHI}" == "amd64" ]; then
    PTF=linux/amd64
    # load is not compatible with multi arch build
    if [[ $WHERE == "--push" ]]; then
      PTF+=,linux/arm64/v8,linux/arm/v7 #,linux/arm/v6
      #enable multi arch build framework
      if [ $isMultiArch -eq 0 ]; then
        enableMultiArch
      fi
    fi
  fi
  #no nodejs for v6
  if [[ ${TBT_VERSION} == "dev" ]]; then
    PTFARG=linux/amd64,linux/arm64/v8,linux/arm/v7
  else
    PTFARG=linux/amd64,linux/arm64/v8,linux/arm/v7,linux/arm/v6
  fi
fi

# Phase 3 : exécute chaque action demandée une seule fois, dans un ordre fixe
# indépendant de l'ordre des options sur la ligne de commande
if [[ ${DO_CONTAINER} -eq 0 && ${DO_PACKAGE} -eq 0 ]]; then
  usage
  exit 0
fi
if [[ ${DO_CONTAINER} -eq 1 ]]; then
  build_container
fi
if [[ ${DO_PACKAGE} -eq 1 ]]; then
  build_package
fi

# Sourced by lock-python.sh and build.sh: the pip options that select wheels for the bundled
# interpreter on the oldest supported host (x86_64, glibc 2.28), not for the build machine.
. ./versions.env
_pyv=${PYTHON_VERSION%.*}
PIP_PLATFORM=(--only-binary :all: --implementation cp --python-version "$_pyv" --abi "cp${_pyv/./}" --abi abi3 --abi none)
for _glibc in 28 27 26 25 24 23 22 21 20 19 18 17 12 5; do PIP_PLATFORM+=(--platform "manylinux_2_${_glibc}_x86_64"); done
PIP_PLATFORM+=(--platform manylinux2014_x86_64 --platform manylinux2010_x86_64 --platform manylinux1_x86_64)

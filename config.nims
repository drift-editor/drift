
switch("define","ChronosAsync")
switch("define","ssl")
when defined(macosx):
  switch("passC", "-Wno-incompatible-function-pointer-types")
  when defined(amd64):
    switch("passC", "-arch x86_64")
    switch("passL", "-arch x86_64")
  elif defined(arm64):
    switch("passC", "-arch arm64")
    switch("passL", "-arch arm64")
# begin Nimble config (version 2)
when withDir(thisDir(), system.fileExists("nimble.paths")):
  include "nimble.paths"
# end Nimble config

switch("path", thisDir() & "/vendor/terminex/src")

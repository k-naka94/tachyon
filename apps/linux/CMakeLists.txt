cmake_minimum_required(VERSION 3.21)
project(tachyon LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
find_package(Qt6 6.4 REQUIRED COMPONENTS Quick QuickControls2 DBus Widgets ShaderTools)

get_filename_component(ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
set(BRIDGE "${CMAKE_BINARY_DIR}/cargo/release/libtachyon_bridge.a")
file(STRINGS "${ROOT}/Cargo.toml" VERSION REGEX "^version = ")
list(GET VERSION 0 VERSION)
string(REGEX REPLACE "^version = \"(.*)\"$" "\\1" VERSION "${VERSION}")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${ROOT}/Cargo.toml")
add_custom_target(bridge
  COMMAND cargo build --release --locked -p tachyon-bridge --target-dir "${CMAKE_BINARY_DIR}/cargo"
  WORKING_DIRECTORY "${ROOT}" BYPRODUCTS "${BRIDGE}" VERBATIM)

add_executable(tachyon-app main.cpp link.cpp link.h sound.cpp sound.h)
add_dependencies(tachyon-app bridge)
target_include_directories(tachyon-app PRIVATE "${ROOT}/crates/bridge")
target_compile_definitions(tachyon-app PRIVATE TACHYON_VERSION="${VERSION}")
target_compile_options(tachyon-app PRIVATE -Wall -Wextra -fstack-protector-strong -D_FORTIFY_SOURCE=2)
target_link_options(tachyon-app PRIVATE -Wl,-z,relro,-z,now)
target_link_libraries(tachyon-app PRIVATE Qt6::Quick Qt6::QuickControls2 Qt6::DBus Qt6::Widgets "${BRIDGE}" dl m pthread)
qt_add_resources(tachyon-app "qml" PREFIX "/" FILES
  qml/Main.qml qml/Stage.qml qml/Tile.qml qml/Chip.qml qml/Dot.qml qml/PushButton.qml qml/Card.qml qml/Devices.qml qml/Folders.qml qml/ScanCode.qml qml/Field.qml qml/Preview.qml qml/SoundButton.qml icon.png)
qt_add_resources(tachyon-app "sounds" PREFIX "/sounds" BASE ../sounds FILES
  ../sounds/orbit-light.wav ../sounds/orbit-heavy.wav ../sounds/send.wav ../sounds/done.wav ../sounds/back.wav ../sounds/offer.wav ../sounds/pull.wav)
qt_add_shaders(tachyon-app "shaders" PREFIX "/" GLSL "100 es,120,150" FILES globe.frag)
install(TARGETS tachyon-app DESTINATION bin)

cmake_minimum_required(VERSION 3.21)
project(lan-drop LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
find_package(Qt6 6.4 REQUIRED COMPONENTS Quick QuickControls2 DBus Widgets ShaderTools)

get_filename_component(ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
set(BRIDGE "${CMAKE_BINARY_DIR}/cargo/release/liblan_drop_bridge.a")
add_custom_target(bridge
  COMMAND cargo build --release --locked -p lan-drop-bridge --target-dir "${CMAKE_BINARY_DIR}/cargo"
  WORKING_DIRECTORY "${ROOT}" BYPRODUCTS "${BRIDGE}" VERBATIM)

add_executable(lan-drop-app main.cpp link.cpp link.h)
add_dependencies(lan-drop-app bridge)
target_include_directories(lan-drop-app PRIVATE "${ROOT}/crates/bridge")
target_compile_options(lan-drop-app PRIVATE -Wall -Wextra -fstack-protector-strong -D_FORTIFY_SOURCE=2)
target_link_options(lan-drop-app PRIVATE -Wl,-z,relro,-z,now)
target_link_libraries(lan-drop-app PRIVATE Qt6::Quick Qt6::QuickControls2 Qt6::DBus Qt6::Widgets "${BRIDGE}" dl m pthread)
qt_add_resources(lan-drop-app "qml" PREFIX "/" FILES
  qml/Main.qml qml/Stage.qml qml/Tile.qml qml/Chip.qml qml/PushButton.qml qml/Card.qml qml/PairCard.qml qml/Field.qml icon.svg)
qt_add_shaders(lan-drop-app "shaders" PREFIX "/" GLSL "100 es,120,150" FILES globe.frag)
install(TARGETS lan-drop-app DESTINATION bin)

#+private
package joints

import "core:math/linalg"
import "core:testing"
import "../../../mjolnir/geometry"
import "../../../mjolnir/mech"

release :: proc(rig: ^mech.Rig) {
  for b in rig.bones do delete(b.name)
  mech.rig_destroy(rig)
}

@(test)
test_a_joint_is_bolted_its_gap_out_along_the_socket_with_its_hardware_on_both_bones :: proc(t: ^testing.T) {
  socket := geometry.Face{{1, 2, 3}, {1, 0, 0}, {0, 0, 1}}
  rig := joint_rig({name = "elbow", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}, size = 0.2}, socket, {})
  defer release(&rig)
  gap := hardware_gap({kind = .HINGE, size = 0.2})
  testing.expect_value(t, len(rig.bones), 2)
  testing.expect_value(t, transmute(mech.Mat)rig.bones[0].rest, mech.IDENTITY)
  pivot := mech.mat_position(transmute(mech.Mat)rig.bones[1].rest)
  testing.expect(t, linalg.length(pivot - (socket.position + gap[0] * socket.normal)) < 1e-5)
  testing.expect(t, linalg.length(mech.mat_vector(transmute(mech.Mat)rig.bones[1].rest, {1, 0, 0}) - socket.forward) < 1e-5, "the hinge turns about the socket's forward")
  on := [2]int{}
  for n in rig.nodes do on[n.bone] += 1
  testing.expect(t, on[0] > 0 && on[1] > 0, "the female half on the holder, the male on the joint")
}

@(test)
test_a_joint_without_a_size_has_no_hardware_and_no_gap :: proc(t: ^testing.T) {
  rig := joint_rig({name = "elbow", kind = .HINGE, min = {-1, 0, 0}, max = {1, 0, 0}}, {normal = {0, 1, 0}, forward = {1, 0, 0}}, {})
  defer release(&rig)
  testing.expect_value(t, len(rig.nodes), 0)
  testing.expect_value(t, mech.mat_position(transmute(mech.Mat)rig.bones[1].rest), [3]f32{})
}

@(test)
test_a_joint_of_several_bones_numbers_them :: proc(t: ^testing.T) {
  rig := joint_rig({name = "wrist", kind = .CARDAN, min = {-1, 0, -1}, max = {1, 0, 1}}, {normal = {0, 1, 0}, forward = {1, 0, 0}}, {})
  defer release(&rig)
  _, first := mech.bone_find(rig, "wrist#0")
  _, second := mech.bone_find(rig, "wrist#1")
  testing.expect(t, first && second)
}

@(test)
test_hardware_scales_with_its_size :: proc(t: ^testing.T) {
  one := hardware_gap({kind = .HINGE, size = 1})
  testing.expect_value(t, hardware_gap({kind = .HINGE, size = 2}), one * 2)
}

@(test)
test_a_balls_stud_grows_with_the_range_it_has_to_clear :: proc(t: ^testing.T) {
  narrow := hardware_gap({kind = .BALL, size = 1, min = {-0.1, 0, -0.1}, max = {0.1, 0, 0.1}})
  wide := hardware_gap({kind = .BALL, size = 1, min = {-1, 0, -1}, max = {1, 0, 1}})
  testing.expect(t, wide[1] > narrow[1], "a wider range needs a longer stud for the flange to clear the socket")
}

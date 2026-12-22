"""A mech's drivers are the Blender drivers of its bones' location and rotation_euler, one for one (mjolnir/mech/rig.odin): an
expression of `frame` and of the location and rotation_euler channels of other bones. What the engine cannot read, a
variable of another kind or a driver of something else, refuses the export."""
import re

from . import convert

OWNER = re.compile(r'^pose\.bones\["(.+)"\]\.(location|rotation_euler)$')
CHANNEL = re.compile(r'^pose\.bones\["(.+)"\]\.(location|rotation_euler)\[(\d)\]$')


class DriverError(Exception):
    pass


def write(arm):
    """The drivers of `arm`'s bones, in the order they were made."""
    out = []
    for fc in arm.animation_data.drivers if arm.animation_data else []:
        owner = OWNER.match(fc.data_path)
        if not owner or fc.driver.type != "SCRIPTED":
            raise DriverError(f"{fc.data_path}: only a scripted driver of a bone's location or rotation_euler plays")
        record = {"piece": owner.group(1), "axis": convert.CHANNELS[(owner.group(2), fc.array_index)], "expression": fc.driver.expression, "vars": []}
        for v in fc.driver.variables:
            t = v.targets[0]
            channel = CHANNEL.match(t.data_path)
            if v.type != "SINGLE_PROP" or t.id != arm or not channel:
                raise DriverError(f'{owner.group(1)}: variable {v.name} must read one channel of a bone of the mech, as pose.bones["x"].rotation_euler[0]')
            record["vars"].append({"name": v.name, "piece": channel.group(1), "axis": convert.CHANNELS[(channel.group(2), int(channel.group(3)))]})
        out.append(record)
    return out


def read(arm, drivers):
    """Put `drivers` on the bones of `arm`."""
    for d in drivers:
        prop, index = convert.BLENDER_CHANNEL[d["axis"]]
        driver = arm.pose.bones[d["piece"]].driver_add(prop, index).driver
        driver.type = "SCRIPTED"
        driver.expression = d["expression"]
        for v in d["vars"]:
            var = driver.variables.new()
            var.name, var.type = v["name"], "SINGLE_PROP"
            var.targets[0].id = arm
            prop, index = convert.BLENDER_CHANNEL[v["axis"]]
            var.targets[0].data_path = f'pose.bones["{v["piece"]}"].{prop}[{index}]'

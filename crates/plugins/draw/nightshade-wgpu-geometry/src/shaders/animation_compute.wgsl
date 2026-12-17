struct AnimBone {
    output_index: u32,
    parent_output_index: i32,
    pose_start: u32,
    pose_count: u32,
    layer_start: u32,
    layer_count: u32,
    flags: u32,
    pad0: u32,
    rest_translation: vec4<f32>,
    rest_rotation: vec4<f32>,
    rest_scale: vec4<f32>,
}

struct AnimClip {
    channel_start: u32,
    channel_count: u32,
    runtime_index: u32,
    mode: u32,
    reference_start: u32,
    reference_count: u32,
    pad0: u32,
    pad1: u32,
}

struct AnimChannel {
    property: u32,
    interpolation: u32,
    input_offset: u32,
    key_count: u32,
    output_offset: u32,
    output_stride: u32,
    pad0: u32,
    pad1: u32,
}

struct AnimSkeleton {
    bone_start: u32,
    bone_count: u32,
    pad0: u32,
    pad1: u32,
    armature_root: mat4x4<f32>,
}

@group(0) @binding(0) var<storage, read> skeletons: array<AnimSkeleton>;
@group(0) @binding(1) var<storage, read> bones: array<AnimBone>;
@group(0) @binding(2) var<storage, read> channels: array<AnimChannel>;
@group(0) @binding(3) var<storage, read> times: array<f32>;
@group(0) @binding(4) var<storage, read> values: array<vec4<f32>>;
@group(0) @binding(5) var<storage, read_write> bone_transforms: array<mat4x4<f32>>;
@group(0) @binding(6) var<storage, read> bone_clips: array<AnimClip>;
@group(0) @binding(7) var<storage, read> clip_runtime: array<vec2<f32>>;

const PROPERTY_TRANSLATION: u32 = 0u;
const PROPERTY_ROTATION: u32 = 1u;
const PROPERTY_SCALE: u32 = 2u;

const INTERP_LINEAR: u32 = 0u;
const INTERP_STEP: u32 = 1u;
const INTERP_CUBIC: u32 = 2u;

fn find_key(input_offset: u32, key_count: u32, time: f32) -> u32 {
    if (key_count <= 1u) {
        return 0u;
    }
    var low: u32 = 0u;
    var high: u32 = key_count - 1u;
    while (low < high) {
        let mid = (low + high + 1u) / 2u;
        if (times[input_offset + mid] <= time) {
            low = mid;
        } else {
            high = mid - 1u;
        }
    }
    if (low > key_count - 2u) {
        return key_count - 2u;
    }
    return low;
}

fn quat_normalize(q: vec4<f32>) -> vec4<f32> {
    let length_squared = dot(q, q);
    if (length_squared <= 0.0) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    return q / sqrt(length_squared);
}

fn quat_slerp(a_in: vec4<f32>, b_in: vec4<f32>, t: f32) -> vec4<f32> {
    let a = quat_normalize(a_in);
    var b = quat_normalize(b_in);
    var cos_theta = dot(a, b);
    if (cos_theta < 0.0) {
        b = -b;
        cos_theta = -cos_theta;
    }
    if (cos_theta > 0.9995) {
        return quat_normalize(a + (b - a) * t);
    }
    let theta = acos(clamp(cos_theta, -1.0, 1.0));
    let sin_theta = sin(theta);
    let wa = sin((1.0 - t) * theta) / sin_theta;
    let wb = sin(t * theta) / sin_theta;
    return quat_normalize(a * wa + b * wb);
}

fn sample_vec3(channel_index: u32, time: f32, fallback: vec4<f32>) -> vec4<f32> {
    let count = channels[channel_index].key_count;
    if (count == 0u) {
        return fallback;
    }
    let stride = channels[channel_index].output_stride;
    if (count == 1u) {
        let center = select(0u, 1u, stride == 3u);
        return values[channels[channel_index].output_offset + center];
    }
    let first_time = times[channels[channel_index].input_offset];
    let last_time = times[channels[channel_index].input_offset + count - 1u];
    if (time <= first_time) {
        let center = select(0u, 1u, stride == 3u);
        return values[channels[channel_index].output_offset + center];
    }
    if (time >= last_time) {
        let base = (count - 1u) * stride;
        let center = select(base, base + 1u, stride == 3u);
        return values[channels[channel_index].output_offset + center];
    }
    let key = find_key(channels[channel_index].input_offset, count, time);
    let key_time = times[channels[channel_index].input_offset + key];
    let next_time = times[channels[channel_index].input_offset + key + 1u];
    let dt = next_time - key_time;
    let local_t = (time - key_time) / dt;

    if (channels[channel_index].interpolation == INTERP_STEP) {
        let center = select(key, key * 3u + 1u, stride == 3u);
        return values[channels[channel_index].output_offset + center];
    }
    if (channels[channel_index].interpolation == INTERP_CUBIC) {
        let base0 = channels[channel_index].output_offset + key * 3u;
        let base1 = channels[channel_index].output_offset + (key + 1u) * 3u;
        let p0 = values[base0 + 1u];
        let m0 = values[base0 + 2u] * dt;
        let p1 = values[base1 + 1u];
        let m1 = values[base1] * dt;
        let t2 = local_t * local_t;
        let t3 = t2 * local_t;
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
        let h10 = t3 - 2.0 * t2 + local_t;
        let h01 = -2.0 * t3 + 3.0 * t2;
        let h11 = t3 - t2;
        return p0 * h00 + m0 * h10 + p1 * h01 + m1 * h11;
    }
    let a = values[channels[channel_index].output_offset + key];
    let b = values[channels[channel_index].output_offset + key + 1u];
    return mix(a, b, local_t);
}

fn sample_quat(channel_index: u32, time: f32, fallback: vec4<f32>) -> vec4<f32> {
    let count = channels[channel_index].key_count;
    if (count == 0u) {
        return fallback;
    }
    let stride = channels[channel_index].output_stride;
    if (count == 1u) {
        let center = select(0u, 1u, stride == 3u);
        return quat_normalize(values[channels[channel_index].output_offset + center]);
    }
    let first_time = times[channels[channel_index].input_offset];
    let last_time = times[channels[channel_index].input_offset + count - 1u];
    if (time <= first_time) {
        let center = select(0u, 1u, stride == 3u);
        return quat_normalize(values[channels[channel_index].output_offset + center]);
    }
    if (time >= last_time) {
        let base = (count - 1u) * stride;
        let center = select(base, base + 1u, stride == 3u);
        return quat_normalize(values[channels[channel_index].output_offset + center]);
    }
    let key = find_key(channels[channel_index].input_offset, count, time);
    let key_time = times[channels[channel_index].input_offset + key];
    let next_time = times[channels[channel_index].input_offset + key + 1u];
    let dt = next_time - key_time;
    let local_t = (time - key_time) / dt;

    if (channels[channel_index].interpolation == INTERP_STEP) {
        let center = select(key, key * 3u + 1u, stride == 3u);
        return quat_normalize(values[channels[channel_index].output_offset + center]);
    }
    if (channels[channel_index].interpolation == INTERP_CUBIC) {
        let base0 = channels[channel_index].output_offset + key * 3u;
        let base1 = channels[channel_index].output_offset + (key + 1u) * 3u;
        let p0 = values[base0 + 1u];
        let m0 = values[base0 + 2u] * dt;
        let p1 = values[base1 + 1u];
        let m1 = values[base1] * dt;
        let t2 = local_t * local_t;
        let t3 = t2 * local_t;
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
        let h10 = t3 - 2.0 * t2 + local_t;
        let h01 = -2.0 * t3 + 3.0 * t2;
        let h11 = t3 - t2;
        return quat_normalize(p0 * h00 + m0 * h10 + p1 * h01 + m1 * h11);
    }
    let a = values[channels[channel_index].output_offset + key];
    let b = values[channels[channel_index].output_offset + key + 1u];
    return quat_slerp(a, b, local_t);
}

fn sample_bone_local(
    rest_translation: vec4<f32>,
    rest_rotation: vec4<f32>,
    rest_scale: vec4<f32>,
    channel_start: u32,
    channel_count: u32,
    time: f32,
) -> mat4x4<f32> {
    var translation = rest_translation;
    var rotation = rest_rotation;
    var scale = rest_scale;

    for (var index = 0u; index < channel_count; index = index + 1u) {
        let channel_index = channel_start + index;
        if (channels[channel_index].property == PROPERTY_TRANSLATION) {
            translation = sample_vec3(channel_index, time, rest_translation);
        } else if (channels[channel_index].property == PROPERTY_ROTATION) {
            rotation = sample_quat(channel_index, time, rest_rotation);
        } else if (channels[channel_index].property == PROPERTY_SCALE) {
            scale = sample_vec3(channel_index, time, rest_scale);
        }
    }

    return compose_matrix(translation.xyz, quat_normalize(rotation), scale.xyz);
}

fn compose_matrix(translation: vec3<f32>, q: vec4<f32>, scale: vec3<f32>) -> mat4x4<f32> {
    let x = q.x;
    let y = q.y;
    let z = q.z;
    let w = q.w;
    let xx = x * x;
    let yy = y * y;
    let zz = z * z;
    let xy = x * y;
    let xz = x * z;
    let yz = y * z;
    let wx = w * x;
    let wy = w * y;
    let wz = w * z;

    let column0 = vec4<f32>(
        (1.0 - 2.0 * (yy + zz)) * scale.x,
        (2.0 * (xy + wz)) * scale.x,
        (2.0 * (xz - wy)) * scale.x,
        0.0,
    );
    let column1 = vec4<f32>(
        (2.0 * (xy - wz)) * scale.y,
        (1.0 - 2.0 * (xx + zz)) * scale.y,
        (2.0 * (yz + wx)) * scale.y,
        0.0,
    );
    let column2 = vec4<f32>(
        (2.0 * (xz + wy)) * scale.z,
        (2.0 * (yz - wx)) * scale.z,
        (1.0 - 2.0 * (xx + yy)) * scale.z,
        0.0,
    );
    let column3 = vec4<f32>(translation, 1.0);
    return mat4x4<f32>(column0, column1, column2, column3);
}

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) global_id: vec3<u32>) {
    let skeleton_index = global_id.x;
    if (skeleton_index >= arrayLength(&skeletons)) {
        return;
    }

    for (var local = 0u; local < skeletons[skeleton_index].bone_count; local = local + 1u) {
        let bone_index = skeletons[skeleton_index].bone_start + local;

        var local_matrix = compose_matrix(
            bones[bone_index].rest_translation.xyz,
            quat_normalize(bones[bone_index].rest_rotation),
            bones[bone_index].rest_scale.xyz,
        );

        var running_weight = 0.0;
        for (var pose_index = 0u; pose_index < bones[bone_index].pose_count; pose_index = pose_index + 1u) {
            let clip_index = bones[bone_index].pose_start + pose_index;
            let runtime = clip_runtime[bone_clips[clip_index].runtime_index];
            let weight = runtime.y;
            if (weight <= 0.0) {
                continue;
            }
            let clip_matrix = sample_bone_local(
                bones[bone_index].rest_translation, bones[bone_index].rest_rotation, bones[bone_index].rest_scale,
                bone_clips[clip_index].channel_start,
                bone_clips[clip_index].channel_count,
                runtime.x,
            );
            let factor = weight / (running_weight + weight);
            local_matrix = blend_local(
                local_matrix[0],
                local_matrix[1],
                local_matrix[2],
                local_matrix[3],
                clip_matrix[0],
                clip_matrix[1],
                clip_matrix[2],
                clip_matrix[3],
                factor,
            );
            running_weight = running_weight + weight;
        }

        if ((bones[bone_index].flags & 1u) != 0u) {
            local_matrix[3] = vec4<f32>(bones[bone_index].rest_translation.xyz, 1.0);
        }

        for (var layer_index = 0u; layer_index < bones[bone_index].layer_count; layer_index = layer_index + 1u) {
            let layer_index_global = bones[bone_index].layer_start + layer_index;
            if (bone_clips[layer_index_global].channel_count == 0u) {
                continue;
            }
            let runtime = clip_runtime[bone_clips[layer_index_global].runtime_index];
            if (runtime.y <= 0.0) {
                continue;
            }
            let layer_weight = clamp(runtime.y, 0.0, 1.0);
            let layer_matrix = sample_bone_local(
                bones[bone_index].rest_translation, bones[bone_index].rest_rotation, bones[bone_index].rest_scale,
                bone_clips[layer_index_global].channel_start,
                bone_clips[layer_index_global].channel_count,
                runtime.x,
            );
            if (bone_clips[layer_index_global].mode == 1u) {
                let reference_matrix = sample_bone_local(
                    bones[bone_index].rest_translation, bones[bone_index].rest_rotation, bones[bone_index].rest_scale,
                    bone_clips[layer_index_global].reference_start,
                    bone_clips[layer_index_global].reference_count,
                    0.0,
                );
                local_matrix = apply_additive(
                    local_matrix[0],
                    local_matrix[1],
                    local_matrix[2],
                    local_matrix[3],
                    layer_matrix[0],
                    layer_matrix[1],
                    layer_matrix[2],
                    layer_matrix[3],
                    reference_matrix[0],
                    reference_matrix[1],
                    reference_matrix[2],
                    reference_matrix[3],
                    layer_weight,
                );
            } else {
                local_matrix = blend_local(
                    local_matrix[0],
                    local_matrix[1],
                    local_matrix[2],
                    local_matrix[3],
                    layer_matrix[0],
                    layer_matrix[1],
                    layer_matrix[2],
                    layer_matrix[3],
                    layer_weight,
                );
            }
        }

        var parent_world = skeletons[skeleton_index].armature_root;
        if (bones[bone_index].parent_output_index >= 0) {
            parent_world = bone_transforms[u32(bones[bone_index].parent_output_index)];
        }
        bone_transforms[bones[bone_index].output_index] = parent_world * local_matrix;
    }
}

fn blend_local(
    from_matrix0: vec4<f32>,
    from_matrix1: vec4<f32>,
    from_matrix2: vec4<f32>,
    from_matrix3: vec4<f32>,
    to_matrix0: vec4<f32>,
    to_matrix1: vec4<f32>,
    to_matrix2: vec4<f32>,
    to_matrix3: vec4<f32>,
    factor: f32,
) -> mat4x4<f32> {
    let from_matrix = mat4x4<f32>(from_matrix0, from_matrix1, from_matrix2, from_matrix3);
    let to_matrix = mat4x4<f32>(to_matrix0, to_matrix1, to_matrix2, to_matrix3);

    let from_t = from_matrix[3].xyz;
    let to_t = to_matrix[3].xyz;
    let translation = mix(from_t, to_t, factor);

    let from_scale = vec3<f32>(
        length(from_matrix[0].xyz),
        length(from_matrix[1].xyz),
        length(from_matrix[2].xyz),
    );
    let to_scale = vec3<f32>(
        length(to_matrix[0].xyz),
        length(to_matrix[1].xyz),
        length(to_matrix[2].xyz),
    );
    let scale = mix(from_scale, to_scale, factor);

    let from_q = matrix_to_quat(from_matrix[0].xyz, from_matrix[1].xyz, from_matrix[2].xyz, from_scale);
    let to_q = matrix_to_quat(to_matrix[0].xyz, to_matrix[1].xyz, to_matrix[2].xyz, to_scale);
    let rotation = quat_slerp(from_q, to_q, factor);

    return compose_matrix(translation, rotation, scale);
}

fn quat_mul(a: vec4<f32>, b: vec4<f32>) -> vec4<f32> {
    return vec4<f32>(
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    );
}

fn quat_conjugate(q: vec4<f32>) -> vec4<f32> {
    return vec4<f32>(-q.x, -q.y, -q.z, q.w);
}

fn matrix_scale(c0: vec3<f32>, c1: vec3<f32>, c2: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(length(c0), length(c1), length(c2));
}

fn apply_additive(
    base0: vec4<f32>, base1: vec4<f32>, base2: vec4<f32>, base3: vec4<f32>,
    layer0: vec4<f32>, layer1: vec4<f32>, layer2: vec4<f32>, layer3: vec4<f32>,
    reference0: vec4<f32>, reference1: vec4<f32>, reference2: vec4<f32>, reference3: vec4<f32>,
    weight: f32,
) -> mat4x4<f32> {
    let base = mat4x4<f32>(base0, base1, base2, base3);
    let layer = mat4x4<f32>(layer0, layer1, layer2, layer3);
    let reference = mat4x4<f32>(reference0, reference1, reference2, reference3);

    let base_translation = base[3].xyz;
    let base_scale = matrix_scale(base[0].xyz, base[1].xyz, base[2].xyz);
    let layer_scale = matrix_scale(layer[0].xyz, layer[1].xyz, layer[2].xyz);
    let reference_scale = matrix_scale(reference[0].xyz, reference[1].xyz, reference[2].xyz);
    let base_rotation = matrix_to_quat(base[0].xyz, base[1].xyz, base[2].xyz, base_scale);
    let layer_rotation = matrix_to_quat(layer[0].xyz, layer[1].xyz, layer[2].xyz, layer_scale);
    let reference_rotation = matrix_to_quat(
        reference[0].xyz,
        reference[1].xyz,
        reference[2].xyz,
        reference_scale,
    );

    let delta_translation = (layer[3].xyz - reference[3].xyz) * weight;
    let new_translation = base_translation + delta_translation;

    let delta_rotation = quat_mul(layer_rotation, quat_conjugate(reference_rotation));
    let weighted_delta = quat_slerp(vec4<f32>(0.0, 0.0, 0.0, 1.0), delta_rotation, weight);
    let new_rotation = quat_normalize(quat_mul(weighted_delta, base_rotation));

    let delta_scale = layer_scale / max(reference_scale, vec3<f32>(0.0001, 0.0001, 0.0001));
    let new_scale = base_scale * mix(vec3<f32>(1.0, 1.0, 1.0), delta_scale, weight);

    return compose_matrix(new_translation, new_rotation, new_scale);
}

fn matrix_to_quat(column0: vec3<f32>, column1: vec3<f32>, column2: vec3<f32>, scale: vec3<f32>) -> vec4<f32> {
    let c0 = column0 / max(scale.x, 1e-8);
    let c1 = column1 / max(scale.y, 1e-8);
    let c2 = column2 / max(scale.z, 1e-8);
    let trace = c0.x + c1.y + c2.z;
    if (trace > 0.0) {
        let s = sqrt(trace + 1.0) * 2.0;
        return quat_normalize(vec4<f32>(
            (c1.z - c2.y) / s,
            (c2.x - c0.z) / s,
            (c0.y - c1.x) / s,
            0.25 * s,
        ));
    } else if (c0.x > c1.y && c0.x > c2.z) {
        let s = sqrt(1.0 + c0.x - c1.y - c2.z) * 2.0;
        return quat_normalize(vec4<f32>(
            0.25 * s,
            (c1.x + c0.y) / s,
            (c2.x + c0.z) / s,
            (c1.z - c2.y) / s,
        ));
    } else if (c1.y > c2.z) {
        let s = sqrt(1.0 + c1.y - c0.x - c2.z) * 2.0;
        return quat_normalize(vec4<f32>(
            (c1.x + c0.y) / s,
            0.25 * s,
            (c2.y + c1.z) / s,
            (c2.x - c0.z) / s,
        ));
    } else {
        let s = sqrt(1.0 + c2.z - c0.x - c1.y) * 2.0;
        return quat_normalize(vec4<f32>(
            (c2.x + c0.z) / s,
            (c2.y + c1.z) / s,
            0.25 * s,
            (c0.y - c1.x) / s,
        ));
    }
}

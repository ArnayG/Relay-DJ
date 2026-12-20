extension StageFilm {
    static let laserRig = """
    // Integrate a narrow conical beam along a view ray. The two closest
    // points are found in 3D, before the floor, catwalk or water surface.
    // The footprint accounts for both divergence and the sensor pixel angle.
    struct LaserRig {
        float3 eye,view;
        float depth,angle;
        float beam(float3 emitter,float3 end,float aperture) const {
            float3 axis=end-emitter,base=eye-emitter;
            float projected=dot(view,axis);
            float along=dot(view,base);
            float determinant=max(.0001f,dot(axis,axis)-projected*projected);
            float t=(dot(base,axis)-along*projected)/determinant;
            float z=t*projected-along;
            if(t<-.04f || t>1.06f || z<.34f || z>depth+1.0f) return 0.0f;
            float3 separation=base+z*view-t*axis;
            float cone=(.012f+.015f*t)*aperture;
            float footprint=z*angle;
            float w2=cone*cone+footprint*footprint;
            float e=dot(separation,separation)/w2;
            if(e>290.0f) return 0.0f;
            float cover=cone*rsqrt(w2);
            float fade=smoothstep(-.02f,.025f,t)*(1-smoothstep(.86f,1.05f,t));
            fade*=smoothstep(.34f,2.7f,z)*smoothstep(-.23f,.32f,depth-z);
            float core=exp2(-e)*cover;
            float scatter=.106f*exp2(-e*.094f)+.016f*exp2(-e*.012f);
            return (core+scatter)*fade*(1-.43f*t);
        }
        float glow(float3 center,float size) const {
            float3 q=center-eye;
            float z=dot(q,view);
            float r=length(q-z*view)/size;
            return smoothstep(-.18f,.55f,depth-z+.32f)*
                   (2.1f*exp2(-sq(r*4.8f))+.55f*exp2(-sq(r))+.055f*exp2(-sq(r*.27f)));
        }
    };

    """
}

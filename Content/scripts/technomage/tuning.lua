-- The Ferrokinetic ward uses native Basic Protection from Air.
return {
    -- Metadata for the passive displacement only. No learnable SpellID.
    relocation = {level=3, school='fire'},
    ranges = {['vcmi-lost-factory:technomage']=1, ['vcmi-lost-factory:ferrokinetic']=2},
    protectionRounds = 3,
    feedback = true,
    trace = false
}
